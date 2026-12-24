//
//  ForecastRoute.swift
//  Haze
//
//  More than one way to the same forecast. Open-Meteo's main address sends a
//  phone to a different machine by country, and none of them speak IPv6, so a
//  network can carry everything else and still never reach it: a reader in
//  Korea had a page that loaded forever while the rest of the phone worked.
//  The same numbers are answered by two other addresses of theirs, one of
//  which does speak IPv6, and whichever answers first is used.
//
//  Each target keeps its own copy of this file, as with the snapshots; keep
//  them identical (ForecastRouteTests checks).
//

import Foundation

nonisolated enum ForecastRoute {
    /// In the order they're tried. The second is Open-Meteo's long-range
    /// address, which thins the hours to every sixth unless told not to.
    static let hosts = ["api.open-meteo.com",
                        "seasonal-api.open-meteo.com",
                        "historical-forecast-api.open-meteo.com"]

    /// How long a route has to itself before the next is tried beside it.
    static let headStart: Duration = .seconds(4)
    /// Between a refusal and the next route: a radio still waking refuses the
    /// first request, and would refuse all three asked at once.
    static let pause: Duration = .milliseconds(700)
    private static let limit: TimeInterval = 12

    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// `url` is written for the main address. Throws only when no route
    /// answers, and always within about twenty seconds. An answer that refuses
    /// the request (a 400, or the rate limit's 429) is still an answer: the
    /// other addresses are not a way round it.
    static func data(from url: URL, session: URLSession = .shared) async throws -> (Data, URLResponse) {
        try await data(from: url, headStart: headStart, pause: pause, favour: .shared) { try await session.data(for: $0) }
    }

    static func data(from url: URL, headStart: Duration, pause: Duration, favour: Favour,
                     fetch: @escaping Fetch) async throws -> (Data, URLResponse) {
        let order = favour.order(hosts)
        let requests = order.compactMap { host in request(url, via: host) }

        enum Event { case answer(Data, URLResponse, Int), failure(Error), next }
        return try await withThrowingTaskGroup(of: Event.self) { group in
            defer { group.cancelAll() }
            var started = 0, running = 0
            var lastError: Error = URLError(.cannotConnectToHost)

            func start(after delay: Duration = .zero) {
                guard started < requests.count else { return }
                let index = started, request = requests[index]
                started += 1
                running += 1
                group.addTask {
                    do {
                        if delay > .zero { try await Task.sleep(for: delay) }
                        let (data, response) = try await fetch(request)
                        if let http = response as? HTTPURLResponse, http.statusCode >= 500 {
                            return .failure(URLError(.badServerResponse))
                        }
                        return .answer(data, response, index)
                    } catch {
                        return .failure(error)
                    }
                }
                group.addTask {
                    try? await Task.sleep(for: delay + headStart)
                    return .next
                }
            }

            start()
            while let event = try await group.next() {
                try Task.checkCancellation()
                switch event {
                case .answer(let data, let response, let index):
                    favour.answered(order[index])
                    return (data, response)
                case .failure(let error):
                    lastError = error
                    running -= 1
                    start(after: pause)
                    if running == 0 { throw lastError }
                case .next:
                    start()
                }
            }
            throw lastError
        }
    }

    static func request(_ url: URL, via host: String) -> URLRequest? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.host = host
        if host.hasPrefix("seasonal") {
            parts.queryItems = (parts.queryItems ?? []) + [.init(name: "temporal_resolution", value: "hourly")]
        }
        #if DEBUG
        // How many of the routes, from the first, to send nowhere.
        if let place = hosts.firstIndex(of: host),
           place < UserDefaults.standard.integer(forKey: "hazeDeadRoutes") { parts.host = "192.0.2.1" }
        #endif
        guard let url = parts.url else { return nil }
        return URLRequest(url: url, timeoutInterval: limit)
    }

    /// The route that last worked goes first for the next hour, so a network
    /// that can't reach the main address waits for it once, not on every page.
    final class Favour: @unchecked Sendable {
        static let shared = Favour()
        private let lock = NSLock()
        private var host: String?
        private var since = Date.distantPast

        func order(_ hosts: [String]) -> [String] {
            lock.withLock {
                guard let host, Date().timeIntervalSince(since) < 3600 else { return hosts }
                return [host] + hosts.filter { $0 != host }
            }
        }

        func answered(_ host: String) {
            lock.withLock {
                guard self.host != host || Date().timeIntervalSince(since) >= 3600 else { return }
                self.host = host
                since = Date()
            }
        }
    }
}
