//
//  RadarTileLoader.swift
//  Weather
//
//  Radar tiles are downloaded and cached by the app rather than left to MapKit.
//  Adding a frame's overlay at alpha 0 does *not* make MapKit fetch its tiles —
//  invisible renderers never draw, so they never load — which meant the first
//  pass through the timeline played against tiles that hadn't started
//  downloading and showed nothing; only the second pass, served from the URL
//  cache, looked right.
//
//  So: the tiles a frame needs are learned from the frame that's on screen (at
//  a given framing every frame needs the exact same tile coordinates), every
//  other frame is fetched up front in playback order, and playback waits on any
//  frame that isn't in the cache yet.
//

import Foundation
import Network

/// Watches the current network path. A full radar timeline is around 35 MB of
/// tiles, so Low Data Mode — the user explicitly asking apps to use less — has
/// to mean something here.
nonisolated final class NetworkConditions: @unchecked Sendable {
    static let shared = NetworkConditions()

    private let lock = NSLock()
    private var constrained = false

    private init() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.withLock { self.constrained = path.isConstrained }
        }
        monitor.start(queue: DispatchQueue(label: "radar.network-conditions"))
    }

    /// True in Low Data Mode.
    var isConstrained: Bool { lock.withLock { constrained } }
}

/// In-memory store of downloaded tile PNGs, shared by the prefetcher and the
/// overlays. An empty entry records a tile the server *definitively* doesn't
/// have (a 404 or an empty body), so a real hole in the radar isn't
/// re-requested on every pass. Transport errors are never recorded here —
/// a timeout is not knowledge about the tile.
nonisolated final class RadarTileStore: @unchecked Sendable {
    static let shared = RadarTileStore()

    private let cache = NSCache<NSURL, NSData>()

    private init() { cache.totalCostLimit = 64 * 1024 * 1024 }

    func data(for url: URL) -> Data? {
        cache.object(forKey: url as NSURL).map { $0 as Data }
    }

    func store(_ data: Data, for url: URL) {
        cache.setObject(data as NSData, forKey: url as NSURL, cost: max(data.count, 1))
    }
}

/// Downloads tiles, collapsing duplicate requests for the same URL so a
/// prefetch and an on-screen draw of the same tile share one download.
actor RadarTileFetcher {
    static let shared = RadarTileFetcher()

    private var inFlight: [URL: Task<Data?, Never>] = [:]

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        // The tile services speak HTTP/1.1, so this is a hard ceiling on how
        // many tiles can be in flight — and tiles are latency-bound (~190 ms
        // each, ~19 KB), not bandwidth-bound. A frame is ~50 tiles and playback
        // wants one every 0.5 s, which needs ~20 in flight; at the default 6 a
        // frame took about 1.9 s, so it stalled permanently. Measured against
        // IEM, throughput scales linearly to at least 24 connections with no
        // errors or throttling — and the total request count is unchanged
        // either way, the requests just stop queueing behind each other.
        config.httpMaximumConnectionsPerHost = 20
        // A stalled tile shouldn't hold playback for a minute.
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    // MARK: RainViewer's allowance

    /// RainViewer counts requests per address per minute and refuses the rest
    /// with a 429. A refused tile is one MapKit asks for again at once, so
    /// without a budget one busy map turns into thousands of refusals and
    /// never draws anything.
    private var sent: [Date] = []
    private var pausedUntil = Date.distantPast
    /// Under the documented hundred a minute, until its replies say more.
    private var allowance = 90

    private static func isMetered(_ url: URL) -> Bool {
        url.host()?.hasSuffix("rainviewer.com") == true
    }

    /// Returns when there is room in this minute's allowance for one more.
    private func waitForTurn() async {
        while true {
            let now = Date()
            sent.removeAll { now.timeIntervalSince($0) >= 60 }
            var wait = pausedUntil.timeIntervalSince(now)
            if sent.count >= allowance, let oldest = sent.first {
                wait = max(wait, 60 - now.timeIntervalSince(oldest))
            }
            guard wait > 0 else {
                sent.append(now)
                return
            }
            try? await Task.sleep(for: .seconds(min(wait, 5) + 0.05))
        }
    }

    /// Reads the allowance off a reply, and holds everything after a refusal.
    private func note(_ http: HTTPURLResponse) {
        if let limit = http.value(forHTTPHeaderField: "x-ratelimit-limit").flatMap(Int.init), limit > 0 {
            allowance = min(max(limit * 6 / 10, 30), 240)
        }
        if http.statusCode == 429 {
            let asked = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 15
            pausedUntil = max(pausedUntil, Date().addingTimeInterval(min(max(asked, 1), 60)))
        }
    }

    /// One tile from the network, in turn where the service meters requests.
    private func download(_ url: URL) async throws -> (Data, URLResponse) {
        guard Self.isMetered(url) else { return try await session.data(from: url) }
        var tries = 0
        while true {
            await waitForTurn()
            let (data, response) = try await session.data(from: url)
            tries += 1
            guard let http = response as? HTTPURLResponse else { return (data, response) }
            note(http)
            if http.statusCode != 429 || tries >= 3 { return (data, response) }
        }
    }

    func data(for url: URL) async -> Data? {
        if let cached = RadarTileStore.shared.data(for: url) {
            return cached.isEmpty ? nil : cached
        }
        if let existing = inFlight[url] { return await existing.value }

        let task = Task<Data?, Never> {
            do {
                let (data, response) = try await self.download(url)
                guard let http = response as? HTTPURLResponse else { return nil }
                // A 404 or a well-formed empty body is the server saying "no
                // tile here" — remember that so the hole isn't re-fetched.
                if http.statusCode == 404
                    || ((200..<300).contains(http.statusCode) && data.isEmpty) {
                    RadarTileStore.shared.store(Data(), for: url)
                    return nil
                }
                // 5xx and other oddities: fail this draw but cache nothing,
                // so the next pass retries.
                guard (200..<300).contains(http.statusCode) else { return nil }
                RadarTileStore.shared.store(data, for: url)
                return data
            } catch {
                // Transport error (timeout, offline blip): cache nothing —
                // the tile heals on the next draw once the network recovers.
                return nil
            }
        }
        inFlight[url] = task
        let data = await task.value
        inFlight[url] = nil
        return data
    }
}

/// Fetches every frame's tiles in playback order and reports which frames are
/// complete. `RadarView` only steps onto frames this says are ready.
@MainActor
@Observable
final class RadarPrefetcher {
    /// Frames whose tiles are all in the store.
    private(set) var readyFrames: Set<Int> = []
    /// While false, playback runs unguarded — so if the tile set is never
    /// learned, the timeline behaves exactly as it did before rather than
    /// waiting on downloads that will never be reported.
    private(set) var isActive = false

    private var signature: String?
    private var job: Task<Void, Never>?
    private var hasStarted = false
    private var armTimeout: Task<Void, Never>?

    /// Where playback is now, so a Low Data Mode session can stay just ahead of
    /// it rather than pulling the whole timeline.
    var playbackIndex = 0

    /// The frame whose picture is really on the map. Playback waits for it, so
    /// the clock can never name an hour the map isn't showing.
    @ObservationIgnored var onScreen: Int?

    /// How many tiles of one frame download at a time — sized to land a whole
    /// frame inside playback's 0.5 s step (see the session's connection limit).
    private var concurrentTiles: Int { NetworkConditions.shared.isConstrained ? 6 : 20 }

    /// How far ahead of playback the download runs in Low Data Mode: enough to
    /// keep the picture moving, little enough that closing the radar early
    /// doesn't mean having paid for hours you never watched.
    private let constrainedLookahead = 6

    func isReady(_ index: Int) -> Bool { !isActive || readyFrames.contains(index) }

    /// Called as soon as a field loads — before the tile set is known — so
    /// playback doesn't sprint through the opening frames while the very first
    /// tiles are still on the wire. If nothing has started downloading shortly
    /// after, the prefetcher stands down and playback runs unguarded.
    func arm() {
        cancel()
        readyFrames = []
        onScreen = nil
        signature = nil
        hasStarted = false
        isActive = true
        armTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, !self.hasStarted else { return }
            self.isActive = false
        }
    }

    /// `urls` holds one list of tile URLs per frame. `signature` identifies the
    /// field and the tile set, so re-reporting the same work is a no-op.
    func start(signature: String, urls: [[URL]], from startIndex: Int) {
        guard signature != self.signature else { return }
        self.signature = signature
        job?.cancel()
        armTimeout?.cancel()
        readyFrames = []
        isActive = true
        hasStarted = true

        let count = urls.count
        let order = playbackOrder(count: count, from: startIndex)
        job = Task { [weak self] in
            for (position, index) in order.enumerated() {
                if Task.isCancelled { return }
                // In Low Data Mode, wait rather than run away from playback.
                while let self, NetworkConditions.shared.isConstrained,
                      position - Self.position(of: playbackIndex, from: startIndex, count: count)
                          > constrainedLookahead {
                    try? await Task.sleep(for: .milliseconds(300))
                    if Task.isCancelled { return }
                }
                guard let limit = self?.concurrentTiles else { return }
                await Self.fetch(urls[index], limit: limit)
                if Task.isCancelled { return }
                // A frame most of whose tiles never came isn't one to show.
                let missing = urls[index].count { RadarTileStore.shared.data(for: $0) == nil }
                if missing * 2 <= urls[index].count { self?.readyFrames.insert(index) }
            }
        }
    }

    /// How far into the play order a frame sits — playback runs forward from
    /// where the view opened and wraps, so this is the distance in that order.
    private static func position(of index: Int, from start: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((index - start) % count + count) % count
    }

    func cancel() {
        job?.cancel()
        job = nil
        armTimeout?.cancel()
        armTimeout = nil
    }

    /// Playback runs forward from wherever the view opens and wraps around, so
    /// download in that order — the frames needed soonest arrive first.
    private func playbackOrder(count: Int, from start: Int) -> [Int] {
        guard count > 0 else { return [] }
        let first = min(max(start, 0), count - 1)
        return Array(first..<count) + Array(0..<first)
    }

    private nonisolated static func fetch(_ urls: [URL], limit: Int) async {
        var pending = urls.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<limit {
                guard let url = pending.next() else { break }
                group.addTask { _ = await RadarTileFetcher.shared.data(for: url) }
            }
            for await _ in group {
                guard !Task.isCancelled, let url = pending.next() else { continue }
                group.addTask { _ = await RadarTileFetcher.shared.data(for: url) }
            }
        }
    }
}
