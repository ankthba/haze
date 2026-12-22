//
//  RadarMapView.swift
//  Weather
//
//  A dark/light MapKit map with the radar over it. The map is only the ground:
//  the rain is a layer of its own, drawn here, because MapKit repaints its tile
//  overlays a square at a time and every step of the animation blinked. Each
//  frame's tiles are pasted into one picture, pinned to the ground it covers,
//  and one picture dissolves into the next at an even weight.
//
//  Tiles come from the app's own cache (see RadarTileLoader). The camera says
//  which tiles are on screen; the frame being shown is fetched first, and the
//  prefetcher brings in the same ground for the rest of the timeline.
//

import SwiftUI
import MapKit
import ImageIO
#if canImport(UIKit)
import UIKit
private typealias RadarPlatformRepresentable = UIViewRepresentable
#else
import AppKit
private typealias RadarPlatformRepresentable = NSViewRepresentable
#endif

extension Place {
    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct RadarMapView: View {
    let center: CLLocationCoordinate2D
    let field: RadarField?
    let currentIndex: Int
    /// Light Apple Maps by day, dark by night — matched to the location.
    var isDay: Bool = false
    /// Degrees of latitude shown — smaller is more zoomed in.
    var span: CLLocationDegrees = 6
    /// Supplied by the animated radar view; nil for the static preview card,
    /// which shows one frame and has nothing to prefetch.
    var prefetcher: RadarPrefetcher? = nil
    /// Pinch to zoom and drag to pan, bounded to the radar's coverage.
    var isInteractive: Bool = false
    /// Bumped by the owner to fly back to the opening framing.
    var resetToken: Int = 0
    /// How long one frame takes to turn into the next; nil to cut.
    var dissolve: Double? = nil
    /// Reports whether the camera has been moved off that framing.
    var onCameraMoved: ((Bool) -> Void)? = nil

    @State private var rain = RadarRain()

    var body: some View {
        ZStack {
            RadarGround(center: center, isDay: isDay, span: span, isInteractive: isInteractive,
                        resetToken: resetToken, rain: rain, onCameraMoved: onCameraMoved)
            RadarRainLayer(rain: rain, center: center)
        }
        .onChange(of: field?.token, initial: true) {
            rain.prefetcher = prefetcher
            rain.adopt(field, showing: currentIndex)
        }
        .onChange(of: currentIndex) { rain.show(currentIndex, over: dissolve) }
        .onDisappear { rain.stop() }
        .onAppear { rain.resume() }
    }
}

// MARK: - The rain

/// One frame's tiles as a single picture, and the ground it covers.
nonisolated struct RadarPicture: @unchecked Sendable {
    let image: CGImage
    let ground: MKMapRect
}

/// What the radar layer is showing: at most two frames, one on its way in and
/// one on its way out.
@MainActor
@Observable
final class RadarRain {
    struct Plate: Identifiable {
        let id: Int
        let frame: Int
        var picture: RadarPicture
        var weight: Double
    }

    private(set) var plates: [Plate] = []
    /// The ground on screen now; the layer pins its pictures to it.
    private(set) var visible = MKMapRect.null

    @ObservationIgnored var prefetcher: RadarPrefetcher?
    @ObservationIgnored private var frames: [RadarFrame] = []
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var index = 0
    @ObservationIgnored private var width: CGFloat = 0
    @ObservationIgnored private var tiles: RadarTileSet?
    /// Pictures of the frames around the one showing, ready to dissolve to.
    @ObservationIgnored private var made: [Int: RadarPicture] = [:]
    @ObservationIgnored private var showing: Task<Void, Never>?
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private var nextID = 0

    func adopt(_ field: RadarField?, showing first: Int) {
        guard token != field?.token else { return }
        token = field?.token
        frames = field?.frames ?? []
        index = first
        plates = []
        made = [:]
        tiles = nil
        retile()
    }

    /// Called on every movement of the camera, so the pictures travel with the
    /// ground; which tiles are needed is only worked out once it rests.
    func moved(to rect: MKMapRect, width: CGFloat) {
        guard rect.width > 0, width > 0 else { return }
        visible = rect
        self.width = width
        settling?.cancel()
        if tiles == nil {
            retile()
        } else {
            settling = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(160))
                if !Task.isCancelled { self?.retile() }
            }
        }
    }

    private func retile() {
        guard !frames.isEmpty, frames.indices.contains(index), !visible.isNull, width > 0 else { return }
        let set = RadarTileSet(covering: visible, width: width,
                               tileSize: frames[index].tileSize, maxZoom: frames[index].maxZoom)
        guard set != tiles else { return }
        tiles = set
        made = [:]
        paint(over: nil)
        if let prefetcher, let token {
            prefetcher.start(signature: "\(token)|\(set)", urls: frames.map(set.urls), from: index)
        }
    }

    func show(_ next: Int, over dissolve: Double?) {
        guard next != index, frames.indices.contains(next) else { return }
        index = next
        paint(over: dissolve)
    }

    func stop() {
        showing?.cancel()
        settling?.cancel()
    }

    func resume() {
        if tiles != nil, plates.isEmpty { paint(over: nil) }
    }

    /// Puts the current frame up: at once if its picture is made, otherwise as
    /// its tiles land, filling in over whatever was there.
    private func paint(over dissolve: Double?) {
        showing?.cancel()
        guard let tiles, frames.indices.contains(index) else { return }
        let index = index, frame = frames[index]
        if let ready = made[index] { put(ready, for: index, over: dissolve) }
        let wasReady = made[index] != nil
        if !wasReady, let grid = frame.grid {
            showing = Task { [weak self] in
                guard let picture = await grid.picture(), !Task.isCancelled else { return }
                self?.made[index] = picture
                self?.put(picture, for: index, over: dissolve)
                await self?.makeReady(after: index)
            }
            return
        }
        let urls = tiles.urls(for: frame)

        showing = Task { [weak self] in
            if !wasReady {
                let loading = Task {
                    await withTaskGroup(of: Void.self) { group in
                        for url in urls { group.addTask { _ = await RadarTileFetcher.shared.data(for: url) } }
                    }
                }
                var landed = -1
                while !Task.isCancelled {
                    let have = urls.count { RadarTileStore.shared.data(for: $0) != nil }
                    if have > landed, have > 0 {
                        landed = have
                        if let picture = await tiles.picture(of: frame), !Task.isCancelled {
                            let whole = have == urls.count
                            // A picture still filling in doesn't restart the dissolve.
                            self?.put(picture, for: index, over: dissolve)
                            if whole { self?.made[index] = picture }
                        }
                    }
                    if have == urls.count || loading.isCancelled { break }
                    try? await Task.sleep(for: .milliseconds(landed < 0 ? 40 : 250))
                }
            }
            await self?.makeReady(after: index)
        }
    }

    /// The next frame's picture, made ahead so the step to it can't stutter,
    /// and the ones behind let go.
    private func makeReady(after index: Int) async {
        guard let tiles, !frames.isEmpty, prefetcher != nil else { return }
        let next = (index + 1) % frames.count
        made = made.filter { $0.key == index || $0.key == next || $0.key == index - 1 }
        guard made[next] == nil else { return }
        if let grid = frames[next].grid {
            if let picture = await grid.picture(), !Task.isCancelled, self.tiles == tiles {
                made[next] = picture
            }
            return
        }
        let urls = tiles.urls(for: frames[next])
        while !Task.isCancelled {
            if urls.allSatisfy({ RadarTileStore.shared.data(for: $0) != nil }) {
                if let picture = await tiles.picture(of: frames[next]), !Task.isCancelled,
                   self.tiles == tiles { made[next] = picture }
                return
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    private func put(_ picture: RadarPicture, for frame: Int, over dissolve: Double?) {
        prefetcher?.onScreen = frame
        // The same frame, over new ground or with more of its tiles in.
        if let top = plates.last, top.frame == frame {
            plates[plates.count - 1].picture = picture
            return
        }
        nextID += 1
        let id = nextID
        guard let dissolve, dissolve > 0, !plates.isEmpty else {
            plates = [Plate(id: id, frame: frame, picture: picture, weight: 1)]
            return
        }
        // Whatever was still leaving is gone by now; only the newest stays.
        plates = [plates[plates.count - 1], Plate(id: id, frame: frame, picture: picture, weight: 0)]
        plates[0].weight = 1
        withAnimation(.linear(duration: dissolve)) {
            plates[0].weight = 0
            plates[1].weight = 1
        }
    }
}

/// The radar pictures, laid on the ground they belong to. The two weights
/// always sum to one and the pictures are added, not stacked, so rain present
/// in both frames holds perfectly steady through the change.
private struct RadarRainLayer: View {
    let rain: RadarRain
    let center: CLLocationCoordinate2D

    var body: some View {
        GeometryReader { geo in
            let visible = rain.visible
            if !visible.isNull {
                let scale = geo.size.width / visible.width
                ZStack {
                    ForEach(rain.plates) { plate in
                        let ground = plate.picture.ground
                        Image(decorative: plate.picture.image, scale: 1)
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: ground.width * scale, height: ground.height * scale)
                            .position(x: (ground.midX - visible.minX) * scale,
                                      y: (ground.midY - visible.minY) * scale)
                            .opacity(plate.weight)
                            .blendMode(.plusLighter)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .compositingGroup()
                // Softened so the radar reads as a gentle wash over the map.
                .opacity(0.6)

                let here = MKMapPoint(center)
                PlacePin()
                    .position(x: (here.x - visible.minX) * scale, y: (here.y - visible.minY) * scale)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Where the forecast is for.
private struct PlacePin: View {
    var body: some View {
        Image(systemName: "mappin")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Color(red: 0.20, green: 0.52, blue: 0.96), in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
    }
}

/// The tiles that cover a stretch of ground at the zoom level that suits it.
nonisolated struct RadarTileSet: Hashable {
    let z: Int
    let minX: Int, maxX: Int, minY: Int, maxY: Int
    let tileSize: Int

    init(covering rect: MKMapRect, width: CGFloat, tileSize: Int, maxZoom: Int) {
        // How wide the whole world would be at this scale, in tiles.
        let across = MKMapSize.world.width / rect.width * Double(width) / Double(tileSize)
        z = min(max(Int(log2(across).rounded()), 1), maxZoom)
        self.tileSize = tileSize
        let side = MKMapSize.world.width / Double(1 << z)
        let last = (1 << z) - 1
        // East and west may run past the edge of the world; they wrap.
        minX = Int((rect.minX / side).rounded(.down))
        maxX = min(Int((rect.maxX / side).rounded(.down)), minX + last)
        minY = min(max(Int((rect.minY / side).rounded(.down)), 0), last)
        maxY = min(max(Int((rect.maxY / side).rounded(.down)), minY), last)
    }

    private var columns: Int { maxX - minX + 1 }
    private var rows: Int { maxY - minY + 1 }

    /// Middle of the screen first: that's where the eye is.
    private var places: [(x: Int, y: Int)] {
        let midX = Double(minX + maxX) / 2, midY = Double(minY + maxY) / 2
        return (minY...maxY).flatMap { y in (minX...maxX).map { (x: $0, y: y) } }
            .sorted { hypot(Double($0.x) - midX, Double($0.y) - midY)
                    < hypot(Double($1.x) - midX, Double($1.y) - midY) }
    }

    private func url(_ x: Int, _ y: Int, of frame: RadarFrame) -> URL? {
        let count = 1 << z
        return URL(string: frame.urlTemplate
            .replacingOccurrences(of: "{z}", with: String(z))
            .replacingOccurrences(of: "{x}", with: String(((x % count) + count) % count))
            .replacingOccurrences(of: "{y}", with: String(y)))
    }

    func urls(for frame: RadarFrame) -> [URL] {
        frame.grid != nil ? [] : places.compactMap { url($0.x, $0.y, of: frame) }
    }

    /// The frame's tiles that have arrived, pasted together.
    @concurrent
    func picture(of frame: RadarFrame) async -> RadarPicture? {
        let size = tileSize
        guard let context = CGContext(
            data: nil, width: columns * size, height: rows * size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        for (x, y) in places {
            guard let url = url(x, y, of: frame),
                  let data = RadarTileStore.shared.data(for: url), !data.isEmpty,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let tile = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            // Core Graphics counts rows from the foot.
            context.draw(tile, in: CGRect(x: (x - minX) * size, y: (maxY - y) * size,
                                          width: size, height: size))
        }
        guard let image = context.makeImage() else { return nil }
        let side = MKMapSize.world.width / Double(1 << z)
        return RadarPicture(image: image, ground: MKMapRect(
            x: Double(minX) * side, y: Double(minY) * side,
            width: Double(columns) * side, height: Double(rows) * side))
    }
}

// MARK: - The ground

/// MKMapView is the same class on both platforms; only the representable
/// protocol and the bits of appearance plumbing differ, so the map is built
/// and updated by shared code behind two thin entry points.
private struct RadarGround: RadarPlatformRepresentable {
    let center: CLLocationCoordinate2D
    let isDay: Bool
    let span: CLLocationDegrees
    let isInteractive: Bool
    let resetToken: Int
    let rain: RadarRain
    let onCameraMoved: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(rain: rain, isInteractive: isInteractive)
    }

    #if canImport(UIKit)
    func makeUIView(context: Context) -> MKMapView { makeMap(context: context) }
    func updateUIView(_ map: MKMapView, context: Context) { updateMap(map, context: context) }
    #else
    func makeNSView(context: Context) -> MKMapView { makeMap(context: context) }
    func updateNSView(_ map: MKMapView, context: Context) { updateMap(map, context: context) }
    #endif

    private func makeMap(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        #if canImport(UIKit)
        map.overrideUserInterfaceStyle = isDay ? .light : .dark
        #else
        map.appearance = NSAppearance(named: isDay ? .aqua : .darkAqua)
        #endif

        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = config

        // Rotation and pitch stay off — radar tiles are flat, north-up imagery.
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.isZoomEnabled = isInteractive
        map.isScrollEnabled = isInteractive
        map.showsCompass = false
        map.showsScale = false
        map.showsUserLocation = false

        // Zoom and pan limits can't be set yet: `setRegion` fits the region to
        // the view's aspect, so what's actually on screen isn't known until
        // layout. They're derived from the real camera in the coordinator.

        #if canImport(UIKit)
        // Drop the Apple Maps attribution below the floating controls panel:
        // by default it hugs the safe area, which is exactly where the panel
        // sits, leaving the logo covered. Ignoring the safe-area margin lets
        // it sit near the very bottom edge, in the clear.
        map.insetsLayoutMarginsFromSafeArea = false
        map.layoutMargins = UIEdgeInsets(top: 0, left: 12, bottom: 6, right: 12)
        #endif

        context.coordinator.frame(on: map, at: center, span: span)

        return map
    }

    private func updateMap(_ map: MKMapView, context: Context) {
        #if canImport(UIKit)
        let style: UIUserInterfaceStyle = isDay ? .light : .dark
        if map.overrideUserInterfaceStyle != style { map.overrideUserInterfaceStyle = style }
        #else
        let appearance: NSAppearance.Name = isDay ? .aqua : .darkAqua
        if map.appearance?.name != appearance { map.appearance = NSAppearance(named: appearance) }
        #endif
        context.coordinator.onCameraMoved = onCameraMoved
        // SwiftUI hands the same MKMapView back when the card is rebuilt for
        // another city, and a map only reads `center` when it's first made —
        // so without this, every city's radar stayed framed on the first one.
        context.coordinator.frame(on: map, at: center, span: span)
        context.coordinator.settleHome(on: map)
        context.coordinator.applyReset(token: resetToken, on: map)
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var onCameraMoved: ((Bool) -> Void)?

        private let rain: RadarRain
        private let isInteractive: Bool
        /// The coordinate the map is currently framed on, so a rebuild for the
        /// same place doesn't re-frame and a rebuild for a new one does.
        private var framed: CLLocationCoordinate2D?
        /// The opening framing, captured once the map has been laid out — what
        /// "reset" returns to and what "moved" is measured against.
        private var homeRegion: MKCoordinateRegion?
        private var resetToken = 0
        private var isMoved = false

        init(rain: RadarRain, isInteractive: Bool) {
            self.rain = rain
            self.isInteractive = isInteractive
        }

        /// Point the map at a place, and do nothing at all if it's already
        /// pointed there — on the interactive map this runs on every update,
        /// and re-framing would yank the camera out from under a pan.
        func frame(on map: MKMapView, at center: CLLocationCoordinate2D,
                   span: CLLocationDegrees) {
            if let framed,
               abs(framed.latitude - center.latitude) < 0.0001,
               abs(framed.longitude - center.longitude) < 0.0001 { return }
            framed = center

            // The last place's fence would clamp the camera short of this one.
            if isInteractive {
                map.setCameraBoundary(nil, animated: false)
                map.setCameraZoomRange(nil, animated: false)
            }
            map.setRegion(MKCoordinateRegion(
                center: center,
                span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)
            ), animated: false)

            // A new city means a new opening framing: what "reset" returns to,
            // and what "moved" is measured against, both belong to this place.
            homeRegion = nil
            if isMoved {
                isMoved = false
                // And the reset button goes with the old framing (after this
                // update, not during it).
                let report = onCameraMoved
                Task { @MainActor in report?(false) }
            }
        }

        /// The opening framing, once layout has given the map a size.
        func settleHome(on map: MKMapView) {
            guard homeRegion == nil, map.bounds.width > 0 else { return }
            homeRegion = map.region
            applyCameraLimits(on: map)
        }

        // MARK: - Camera

        /// Measured from the framing the map actually settled on, not from the
        /// requested span — `setRegion` widens the region to fit the screen's
        /// aspect, so a formula-derived limit lands in the wrong place and
        /// MapKit clamps the opening camera to it.
        private func applyCameraLimits(on map: MKMapView) {
            guard isInteractive, let home = homeRegion else { return }
            let distance = map.camera.centerCoordinateDistance
            guard distance > 0 else { return }

            // The tile services publish a limited range of zoom levels, and the
            // composite only covers so much ground — so movement is fenced to
            // roughly six times in, half again out, and one screen of panning.
            map.setCameraZoomRange(
                MKMapView.CameraZoomRange(minCenterCoordinateDistance: distance / 6,
                                          maxCenterCoordinateDistance: distance * 1.5),
                animated: false)
            map.setCameraBoundary(
                MKMapView.CameraBoundary(coordinateRegion: MKCoordinateRegion(
                    center: home.center,
                    span: MKCoordinateSpan(latitudeDelta: home.span.latitudeDelta * 2,
                                           longitudeDelta: home.span.longitudeDelta * 2))),
                animated: false)
        }

        func applyReset(token: Int, on map: MKMapView) {
            guard token != resetToken else { return }
            resetToken = token
            guard let homeRegion else { return }
            // Out of the SwiftUI update pass: moving the camera calls back into
            // the delegate, which touches state the view is reading right now.
            Task { @MainActor in map.setRegion(homeRegion, animated: true) }
        }

        /// Every frame of a pinch or a drag, so the rain moves with the ground.
        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            let rect = mapView.visibleMapRect, width = mapView.bounds.width
            // This can arrive in the middle of a SwiftUI update, when nothing
            // it reads may change; mid-gesture it never does.
            if homeRegion == nil {
                Task { @MainActor in rain.moved(to: mapView.visibleMapRect, width: mapView.bounds.width) }
            } else {
                rain.moved(to: rect, width: width)
            }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            Task { @MainActor in rain.moved(to: mapView.visibleMapRect, width: mapView.bounds.width) }
            // The map settling into its laid-out region is the first reliable
            // read of the opening framing — `updateUIView` can run before the
            // view has any bounds, and with playback paused it may not run again.
            if homeRegion == nil, mapView.bounds.width > 0 {
                homeRegion = mapView.region
                applyCameraLimits(on: mapView)
                return
            }
            let moved = isOffHome(mapView)
            guard moved != isMoved else { return }
            isMoved = moved
            let report = onCameraMoved
            Task { @MainActor in report?(moved) }
        }

        private func isOffHome(_ map: MKMapView) -> Bool {
            guard let home = homeRegion else { return false }
            let region = map.region
            let zoom = region.span.latitudeDelta / home.span.latitudeDelta
            if zoom < 0.95 || zoom > 1.05 { return true }
            return abs(region.center.latitude - home.center.latitude) > home.span.latitudeDelta * 0.05
                || abs(region.center.longitude - home.center.longitude) > home.span.longitudeDelta * 0.05
        }
    }
}
