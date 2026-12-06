//
//  PrecipitationOverlay.swift
//  Weather
//
//  The nearest precipitation, drawn over the page: the drops close enough to
//  land on things. Rain breaks into a small splash on the top edge of any
//  glass surface it meets, hail bounces off it, and snow lies there: it
//  builds into a drift along the edge, deeper where more has landed, slumps
//  under its own weight and melts away once the snow stops. The far sheets
//  behind the page are the shader's
//  (SkyWeather.metal); this is only the few dozen particles in front.
//

import SwiftUI

/// Where the glass surfaces currently are, in global coordinates. Each
/// GlassSurface keeps its own entry up to date; the overlay reads the lot
/// once a frame. Not observable on purpose: nothing should re-render because
/// a card scrolled.
final class PrecipColliders {
    static let shared = PrecipColliders()
    var rects: [UUID: CGRect] = [:]
}

private struct CatchesRainKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PrecipCollidersKey: EnvironmentKey {
    static let defaultValue = PrecipColliders.shared
}

extension EnvironmentValues {
    /// Which weather the glass here stands in: the page's, unless a window
    /// of its own (the Mac's menu bar panel) keeps a separate fall.
    var precipColliders: PrecipColliders {
        get { self[PrecipCollidersKey.self] }
        set { self[PrecipCollidersKey.self] = newValue }
    }

    /// Whether glass in this part of the tree is out in the weather: on the
    /// page and its rail, so rain lands on it. Off everywhere else, so a
    /// sheet or a folded-away panel never stops drops in mid-air.
    var catchesRain: Bool {
        get { self[CatchesRainKey.self] }
        set { self[CatchesRainKey.self] = newValue }
    }
}

/// Registers a view's frame among the things precipitation lands on, where
/// the surrounding tree says its glass is out in the weather.
private struct RainCollider: ViewModifier {
    @Environment(\.catchesRain) private var catchesRain
    @Environment(\.precipColliders) private var registry
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if catchesRain { registry.rects[id] = frame }
            }
            .onDisappear { registry.rects[id] = nil }
    }
}

extension View {
    func rainCollider() -> some View { modifier(RainCollider()) }
}

struct PrecipitationOverlay: View {
    let scene: SkyScene
    /// The fall this layer runs and the glass it lands on: the app's one
    /// main page by default. A window with a fall of its own passes its own
    /// pair and has the loose snow drawn here too (`drawsFront`), having no
    /// separate front layer.
    var sim = PrecipSim.shared
    var colliders = PrecipColliders.shared
    var drawsFront = false
    @Environment(\.weatherPaused) private var weatherPaused
    /// Stays on a moment after the fall stops, so the last of it fades out
    /// instead of vanishing.
    @State private var lingering = false

    var body: some View {
        content
            .task(id: scene.hasNear) {
                if scene.hasNear {
                    lingering = true
                    if !drawsFront { PrecipFront.shared.active = true }
                } else {
                    try? await Task.sleep(for: .seconds(1.2))
                    if Task.isCancelled { return }
                    lingering = false
                    if !drawsFront { PrecipFront.shared.active = false }
                }
            }
    }

    @ViewBuilder private var content: some View {
        if (scene.hasNear || lingering) && !SkyWeatherLayer.isStill {
            // (The shader draws the many far drops; these are the few near ones.)
            GeometryReader { geo in
                let origin = geo.frame(in: .global).origin
                // Fog alone only drifts: it has no need of every frame.
                FrameTimeline(fast: scene.hasFall || lingering, paused: weatherPaused) { date in
                    let surfaces = self.colliders.rects
                    let ids = Array(surfaces.keys)
                    let colliders = ids.map { surfaces[$0]!.offsetBy(dx: -origin.x, dy: -origin.y) }
                    Canvas { context, size in
                        sim.origin = origin
                        sim.step(to: date, size: size, scene: scene, ids: ids, colliders: colliders)
                        sim.draw(in: &context)
                        if drawsFront {
                            var front = context
                            sim.drawFront(in: &front, shift: .zero)
                        }
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }
}

/// Whether the front layer has anything to draw. The one thing here that is
/// observed: it changes when the weather does, not every frame.
@Observable final class PrecipFront {
    static let shared = PrecipFront()
    var active = false
}

/// The layer above everything, bars and buttons included: snow that has
/// broken off a drift falls in front of whatever is below it. Mounted once,
/// over the whole screen; it only draws what PrecipitationOverlay stepped.
struct PrecipitationFrontOverlay: View {
    var body: some View {
        if PrecipFront.shared.active && !SkyWeatherLayer.isStill {
            GeometryReader { geo in
                let origin = geo.frame(in: .global).origin
                FrameTimeline(fast: true) { date in
                    Canvas { context, _ in
                        _ = date
                        let sim = PrecipSim.shared
                        sim.drawFront(in: &context,
                                      shift: CGPoint(x: sim.origin.x - origin.x, y: sim.origin.y - origin.y))
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The particles. A reference type the Canvas steps and draws each frame, so
/// no SwiftUI state changes sixty times a second.
nonisolated final class PrecipSim {
    /// One for the app: the page's layer steps it, the front layer draws
    /// from it.
    static let shared = PrecipSim()

    private struct Drop { var x, y, vx, vy, length, alpha, width: CGFloat }
    private struct Spray { var x, y, vx, vy, age, life, radius: CGFloat }
    private struct Crown { var x, y, age: CGFloat }
    private struct Flake { var x, y, vy, radius, phase, alpha: CGFloat }
    private struct Pellet { var x, y, vx, vy, radius: CGFloat; var bounces = 0 }
    /// A piece of a drift that has let go: a slab the width of the stretch
    /// it came from, waiting its turn as the crack runs along, then falling.
    private struct Chunk { var x, y, vx, vy, w, h, angle, spin, wait, seed: CGFloat; var origin: UUID }
    /// Loose snow in the air: what a falling slab sheds and what it throws
    /// up where it lands.
    private struct Powder { var x, y, vx, vy, radius, age, life: CGFloat }
    /// Rainwater gathering under a surface's lower edge until it is heavy
    /// enough to let go.
    private struct Bead { var id: UUID; var dx, size, grown, pace: CGFloat }
    /// The drop a bead becomes.
    private struct Drip { var x, y, vy, size: CGFloat; var origin: UUID }
    /// A hailstone come to rest on a surface, for the moment before it melts.
    private struct Rest { var id: UUID; var dx, radius, age, life: CGFloat }

    private var drops: [Drop] = []
    private var sprays: [Spray] = []
    private var crowns: [Crown] = []
    private var flakes: [Flake] = []
    private var pellets: [Pellet] = []
    private var chunks: [Chunk] = []
    private var powder: [Powder] = []
    private var beads: [Bead] = []
    private var drips: [Drip] = []
    private var rests: [Rest] = []
    /// How wet each surface is: what its drips are fed from.
    private var wet: [UUID: CGFloat] = [:]
    /// Drifts a falling slab has just hit hard enough to shake loose.
    private var shaken: [(id: UUID, x: CGFloat)] = []
    /// The lightning's brightness this frame, and how thick the fog is.
    private var flash: CGFloat = 0
    private var fog: CGFloat = 0
    #if DEBUG
    private static let countsFrames = ProcessInfo.processInfo.arguments.contains("-hazeFPS")
    private var frames = 0
    private var counted = Date()
    #endif
    /// Where this layer's canvas stands on the screen, for the front layer.
    var origin: CGPoint = .zero
    private var last: Date?
    private var clock: CGFloat = 0
    private var size: CGSize = .zero
    /// How far the fall has come on: it arrives and leaves over a second or
    /// so, never all at once.
    private var onset: CGFloat = 0

    /// Snow lying along a surface's top edge: its depth every few points
    /// across. Kept by the surface's own identity, so a card that scrolls
    /// takes its drift with it.
    private var piles: [UUID: [CGFloat]] = [:]
    private var ids: [UUID] = []
    private var rects: [CGRect] = []
    private static let bin: CGFloat = 3
    private static let deepest: CGFloat = 13
    #if DEBUG
    /// `-hazeSlide`: snow builds and slides many times faster, for checking.
    private static let hurry: CGFloat = ProcessInfo.processInfo.arguments.contains("-hazeSlide") ? 6 : 1
    #else
    private static let hurry: CGFloat = 1
    #endif

    /// Lumps along a drift: the same ones every frame for the same surface.
    private func lump(_ x: CGFloat, _ seed: CGFloat) -> CGFloat {
        func hash(_ i: CGFloat) -> CGFloat {
            let v = sin(i * 127.1 + seed * 311.7) * 43758.5453
            return v - v.rounded(.down)
        }
        let i = x.rounded(.down), f = x - i
        let t = f * f * (3 - 2 * f)
        return hash(i) * (1 - t) + hash(i + 1) * t
    }

    /// How deep a surface can hold snow: a wide card carries a real drift,
    /// a round button only a cap.
    private func capacity(of rect: CGRect) -> CGFloat {
        min(Self.deepest, max(5, rect.width * 0.045)) * heap
    }

    /// How much deeper than life the snow lies. One everywhere in the app;
    /// the icons heap it on their letters, which are too small to carry a
    /// drift anyone could see.
    var heap: CGFloat = 1

    private func rnd(_ range: ClosedRange<CGFloat>) -> CGFloat { .random(in: range) }

    // MARK: Colliding

    /// The height of a surface's top edge at `x`, or nil if `x` misses it.
    /// Pills and round buttons curve away at the ends; cards barely do.
    private func top(of rect: CGRect, at x: CGFloat) -> CGFloat? {
        guard x >= rect.minX, x <= rect.maxX else { return nil }
        let r = rect.height <= 110 ? min(rect.height, rect.width) / 2 : 26
        let inset = min(x - rect.minX, rect.maxX - x)
        guard inset < r else { return rect.minY }
        let dx = r - inset
        return rect.minY + r - (r * r - dx * dx).squareRoot()
    }

    /// The first surface a particle crosses falling from `y0` to `y1` at `x`.
    private func landing(x: CGFloat, from y0: CGFloat, to y1: CGFloat,
                         on colliders: [CGRect]) -> CGFloat? {
        var best: CGFloat?
        for rect in colliders {
            guard let edge = top(of: rect, at: x), edge >= y0, edge < y1 else { continue }
            if best == nil || edge < best! { best = edge }
        }
        return best
    }

    /// The same, and which surface it was.
    private func landingIndex(x: CGFloat, from y0: CGFloat, to y1: CGFloat,
                              on colliders: [CGRect], skipping skip: UUID? = nil) -> (edge: CGFloat, index: Int)? {
        var best: (edge: CGFloat, index: Int)?
        for (j, rect) in colliders.enumerated() where ids[j] != skip {
            guard let edge = top(of: rect, at: x), edge >= y0, edge < y1 else { continue }
            if best == nil || edge < best!.edge { best = (edge, j) }
        }
        return best
    }

    /// The height of a surface's lower edge at `x`: the top's mirror image.
    private func bottom(of rect: CGRect, at x: CGFloat) -> CGFloat? {
        top(of: rect, at: x).map { rect.maxY - ($0 - rect.minY) }
    }

    private func inside(_ colliders: [CGRect], x: CGFloat, y: CGFloat) -> Bool {
        colliders.contains { $0.insetBy(dx: 2, dy: 3).contains(CGPoint(x: x, y: y)) }
    }

    // MARK: Lying snow

    /// How deep the snow lies on a surface at `x`.
    private func depth(on id: UUID, rect: CGRect, at x: CGFloat) -> CGFloat {
        guard let pile = piles[id], pile.count > 1 else { return 0 }
        let f = (x - rect.minX) / Self.bin
        let i = Int(f.rounded(.down))
        guard i >= 0, i < pile.count - 1 else { return 0 }
        let t = f - CGFloat(i)
        return pile[i] * (1 - t) + pile[i + 1] * t
    }

    /// A flake's worth of snow, heaped where it landed. The deeper the drift
    /// already is, the less of it stays.
    private func deposit(_ amount: CGFloat, on id: UUID, rect: CGRect, at x: CGFloat) {
        let count = max(2, Int(rect.width / Self.bin) + 1)
        var pile = piles[id] ?? []
        if pile.count != count { pile = Array(repeating: 0, count: count) }
        let centre = Int(((x - rect.minX) / Self.bin).rounded())
        for k in -4...4 where pile.indices.contains(centre + k) {
            let room = max(0, 1 - pile[centre + k] / capacity(of: rect))
            pile[centre + k] += amount * exp(-CGFloat(k * k) / 4.5) * room
        }
        piles[id] = pile
    }

    /// A stretch of drift breaks away. The crack starts at `centre` and runs
    /// outward, so the middle goes first and the ends follow; it comes off
    /// in slabs a few points wide, not as dust.
    private func release(from pile: inout [CGFloat], id: UUID, rect: CGRect, centre: Int, reach: Int) {
        var k = -reach
        while k <= reach {
            let span = Int(rnd(3...6))
            var tallest: CGFloat = 0
            var first = Int.max, last = Int.min
            for i in (centre + k)..<(centre + k + span) where pile.indices.contains(i) && abs(i - centre) <= reach {
                let share = 0.94 * (1 - pow(abs(CGFloat(i - centre)) / CGFloat(reach + 1), 2))
                let gone = pile[i] * share
                guard gone > 0.35 else { continue }
                pile[i] -= gone
                tallest = max(tallest, gone)
                first = min(first, i)
                last = max(last, i)
            }
            k += span
            guard first <= last, chunks.count < 110 else { continue }
            let middle = CGFloat(first + last) / 2
            let x = rect.minX + middle * Self.bin
            guard let edge = top(of: rect, at: x) else { continue }
            let off = middle - CGFloat(centre)
            chunks.append(Chunk(x: x, y: edge - tallest / 2,
                                vx: off * rnd(0.6...1.8) + rnd(-7...7), vy: rnd(0...10),
                                w: CGFloat(last - first + 1) * Self.bin + 2.5, h: max(2.4, tallest),
                                angle: 0, spin: rnd(-2.4...2.4),
                                wait: abs(off) * 0.016 + rnd(0...0.05), seed: rnd(0...100), origin: id))
        }
    }

    /// A slab comes down on a surface: most of it stays, heaped where it
    /// hit, the rest goes up as powder, and a deep drift under it may go too.
    private func impact(_ c: Chunk, on j: Int, at surface: CGFloat) {
        let rect = rects[j], id = ids[j]
        let mass = c.w * c.h
        let count = max(2, Int(rect.width / Self.bin) + 1)
        var pile = piles[id] ?? []
        if pile.count != count { pile = Array(repeating: 0, count: count) }
        let centre = Int(((c.x - rect.minX) / Self.bin).rounded())
        let half = max(2, Int(c.w / Self.bin * 0.8))
        let each = mass * 0.7 / Self.bin / CGFloat(half * 2 + 1) * 1.5
        for k in -half...half where pile.indices.contains(centre + k) {
            pile[centre + k] += each * (1 - abs(CGFloat(k)) / CGFloat(half + 1))
        }
        piles[id] = pile

        let hard = min(1.5, 0.5 + c.vy / 600)
        for _ in 0..<Int(10 + mass / 3) where powder.count < 700 {
            powder.append(Powder(x: c.x + rnd(-c.w / 2...c.w / 2), y: surface - rnd(0...2),
                                 vx: rnd(-85...85) * hard, vy: -rnd(6...60) * hard,
                                 radius: rnd(0.7...2.0), age: 0, life: rnd(0.5...1.2)))
        }
        if mass > 16, depth(on: id, rect: rect, at: c.x) > capacity(of: rect) * 0.4, rnd(0...1) < 0.6 {
            shaken.append((id, c.x))
        }
    }

    /// The drifts' own slow life: the fine snow nobody sees land, the slump
    /// of anything too steep to stand, and the melt once it stops.
    private func settle(dt: CGFloat, snow: CGFloat, rain: CGFloat) {
        piles = piles.filter { ids.contains($0.key) }
        for (j, id) in ids.enumerated() {
            let rect = rects[j]
            let count = max(2, Int(rect.width / Self.bin) + 1)
            var pile = piles[id] ?? []
            if pile.count != count {
                guard snow > 0 else { piles[id] = nil; continue }
                pile = Array(repeating: 0, count: count)
            }
            if snow > 0 {
                for i in pile.indices {
                    pile[i] += snow * 0.11 * heap * Self.hurry * dt * rnd(0...2) * max(0, 1 - pile[i] / capacity(of: rect))
                }
            } else {
                let melt = (1.1 + 5 * rain) * dt
                for i in pile.indices { pile[i] = max(0, pile[i] - melt) }
                if pile.allSatisfy({ $0 == 0 }) { piles[id] = nil; continue }
            }
            // Snow stands only so steep; past that it slides to the lower side.
            let steepest: CGFloat = 2.4 * heap
            for i in 0..<(pile.count - 1) {
                let d = pile[i] - pile[i + 1]
                if abs(d) > steepest {
                    let move = (abs(d) - steepest) * 0.5 * (d > 0 ? 1 : -1)
                    pile[i] -= move
                    pile[i + 1] += move
                }
            }
            // And it rounds off, thinning to nothing where the edge curves away.
            let radius = rect.height <= 110 ? min(rect.height, rect.width) / 2 : 26
            var smooth = pile
            for i in pile.indices {
                let a = pile[max(i - 1, 0)], b = pile[min(i + 1, pile.count - 1)]
                smooth[i] = pile[i] + (a + b - 2 * pile[i]) * min(0.45, 1.4 * dt)
                let inset = min(CGFloat(i), CGFloat(pile.count - 1 - i)) * Self.bin
                // A drift never stands on the rounded shoulder itself: it
                // ends in a rounded nose short of where the edge curves away.
                let hold: CGFloat
                if rect.width < radius * 3.2 {
                    // A round button wears its snow as a cap over the crown.
                    let off = abs(CGFloat(i) * Self.bin - rect.width / 2) / (rect.width * 0.36)
                    hold = max(0, 1 - off * off)
                } else {
                    let shoulder = min(1, max(0, (inset - radius * 0.8) / max(radius * 1.1, 16)))
                    hold = shoulder * shoulder * (3 - 2 * shoulder)
                }
                smooth[i] = min(smooth[i], capacity(of: rect) * hold * 1.2)
            }
            // Deep snow does not stay put for ever: now and then a stretch
            // of it lets go, the deeper the likelier, and the bare patch
            // starts to fill again. A slab landing on it from above can set
            // off a bigger one.
            let limit = capacity(of: rect)
            if snow > 0, let start = smooth.indices.randomElement(),
               smooth[start] > limit * 0.62,
               rnd(0...1) < dt * 0.07 * Self.hurry * (smooth[start] / limit) * CGFloat(smooth.count) / 40 {
                release(from: &smooth, id: id, rect: rect, centre: start, reach: Int(rnd(5...12)))
            }
            for hit in shaken where hit.id == id {
                let centre = Int(((hit.x - rect.minX) / Self.bin).rounded())
                release(from: &smooth, id: id, rect: rect, centre: centre, reach: Int(rnd(12...26)))
            }
            piles[id] = smooth
        }
        shaken.removeAll()
    }

    // MARK: Spawning

    private func newDrop(slant: CGFloat, anywhere: Bool) -> Drop {
        let near = rnd(0.55...1)
        let vy = rnd(1050...1450) * near
        let reach = size.height * abs(slant)
        return Drop(x: rnd(-reach...(size.width + reach)),
                    y: anywhere ? rnd(-size.height * 0.2...size.height) : rnd(-size.height * 0.35...(-10)),
                    vx: vy * slant, vy: vy,
                    length: vy * 0.030,
                    // The nearest drops are out of focus: wider and fainter.
                    alpha: rnd(0.07...0.16) * (1.5 - 0.6 * near),
                    width: 0.6 + 1.5 * near * near)
    }

    private func newFlake(anywhere: Bool) -> Flake {
        let near = rnd(0.4...1)
        return Flake(x: rnd(-20...(size.width + 20)),
                     y: anywhere ? rnd(0...size.height) : rnd(-40...(-4)),
                     vy: rnd(38...78) * near,
                     radius: rnd(1.3...3.0) * near,
                     phase: rnd(0...6.28),
                     alpha: rnd(0.45...0.85))
    }

    private func newPellet(slant: CGFloat, anywhere: Bool) -> Pellet {
        let vy = rnd(950...1300)
        return Pellet(x: rnd(0...size.width),
                      y: anywhere ? rnd(-size.height...0) : rnd(-size.height * 0.5...(-10)),
                      vx: vy * slant, vy: vy, radius: rnd(1.5...2.7))
    }

    private func splash(x: CGFloat, y: CGFloat, strength: CGFloat) {
        guard sprays.count < 240 else { return }
        crowns.append(Crown(x: x, y: y, age: 0))
        for _ in 0..<Int.random(in: 3...5) {
            sprays.append(Spray(x: x, y: y,
                                vx: rnd(-95...95) * strength,
                                vy: -rnd(40...180) * strength,
                                age: 0, life: rnd(0.16...0.38),
                                radius: rnd(0.35...0.9)))
        }
    }

    // MARK: Stepping

    func step(to date: Date, size newSize: CGSize, scene: SkyScene, ids: [UUID], colliders: [CGRect]) {
        self.ids = ids
        rects = colliders
        let dt = CGFloat(min(max(date.timeIntervalSince(last ?? date), 0), 1.0 / 20.0))
        let first = last == nil || newSize != size
        last = date
        size = newSize
        clock += dt
        #if DEBUG
        // `-hazeFPS`: how often this layer is really drawn, once a second.
        if Self.countsFrames {
            frames += 1
            if date.timeIntervalSince(counted) >= 1 {
                print("haze-fps \(frames) thermal \(ProcessInfo.processInfo.thermalState.rawValue)")
                frames = 0
                counted = date
            }
        }
        #endif
        guard size.width > 0, size.height > 0 else { return }
        onset = scene.hasNear ? min(1, onset + dt / 1.3) : max(0, onset - dt / 0.9)
        flash = CGFloat(SkyWeatherLayer.flash(storm: scene.storm, at: date))
        fog = CGFloat(scene.fog)
        // Fog wets what it touches: slowly, but enough to drip now and then.
        if fog > 0.08 {
            for id in ids { wet[id, default: 0] += fog * 0.05 * dt }
        }
        let area = size.width * size.height / (400 * 800)
        let slant = CGFloat(scene.slant)

        // Rain.
        let wantDrops = scene.rain > 0 ? Int(area * (6 + 46 * scene.rain)) : 0
        while drops.count < wantDrops { drops.append(newDrop(slant: slant, anywhere: first)) }
        var i = 0
        while i < drops.count {
            var d = drops[i]
            let y0 = d.y
            d.x += d.vx * dt
            d.y += d.vy * dt
            var spent = d.y - d.length > size.height
            if let hit = landingIndex(x: d.x, from: y0, to: d.y, on: colliders) {
                if hit.edge > 0 {
                    splash(x: d.x, y: hit.edge, strength: 0.7 + 0.3 * d.vy / 1350)
                    wet[ids[hit.index], default: 0] += 0.07
                }
                spent = true
            } else if inside(colliders, x: d.x, y: d.y) {
                spent = true        // a surface scrolled up under it
            }
            if spent {
                if drops.count > wantDrops { drops.remove(at: i); continue }
                d = newDrop(slant: slant, anywhere: false)
            }
            drops[i] = d
            i += 1
        }

        // What a landed drop throws up.
        sprays = sprays.compactMap { s in
            var s = s
            s.age += dt
            guard s.age < s.life else { return nil }
            s.vy += 900 * dt
            s.x += s.vx * dt
            s.y += s.vy * dt
            return s
        }
        crowns = crowns.compactMap { c in
            var c = c
            c.age += dt
            return c.age < 0.18 ? c : nil
        }

        // Water that landed runs to the lower edge, hangs there and drips.
        wet = wet.filter { ids.contains($0.key) }
        for (j, id) in ids.enumerated() {
            guard var level = wet[id] else { continue }
            level = min(level, 2.5) - 0.22 * dt
            if level <= 0 { wet[id] = nil; continue }
            let rect = colliders[j]
            let radius = rect.height <= 110 ? min(rect.height, rect.width) / 2 : 26
            let room = rect.width - radius * 1.2
            if room > 4, beads.count < 48, rnd(0...1) < dt * level * 0.9 * min(1.6, room / 160) {
                beads.append(Bead(id: id, dx: radius * 0.6 + rnd(0...room), size: rnd(1.5...2.6),
                                  grown: 0, pace: rnd(0.7...1.6)))
                level -= 0.18
            }
            wet[id] = max(level, 0.001)
        }
        beads = beads.compactMap { b in
            guard let j = ids.firstIndex(of: b.id) else { return nil }
            var b = b
            b.grown += dt / b.pace
            guard b.grown >= 1 else { return b }
            let rect = colliders[j]
            if let edge = bottom(of: rect, at: rect.minX + b.dx), drips.count < 60 {
                drips.append(Drip(x: rect.minX + b.dx, y: edge + b.size, vy: 30, size: b.size, origin: b.id))
            }
            return nil
        }
        drips = drips.compactMap { d in
            var d = d
            let y0 = d.y
            d.vy += 1500 * dt
            d.y += d.vy * dt
            if let hit = landingIndex(x: d.x, from: y0, to: d.y, on: colliders, skipping: d.origin) {
                if hit.edge > 0 {
                    splash(x: d.x, y: hit.edge, strength: 1.1)
                    wet[ids[hit.index], default: 0] += 0.12
                }
                return nil
            }
            return d.y > size.height + 10 ? nil : d
        }

        // Snow.
        let wantFlakes = scene.snow > 0 ? Int(area * (14 + 60 * scene.snow)) : 0
        while flakes.count < wantFlakes { flakes.append(newFlake(anywhere: first)) }
        i = 0
        while i < flakes.count {
            var f = flakes[i]
            var spent = false
            let y0 = f.y
            f.x += (sin(f.phase + clock * 1.3) * 14 + f.vy * slant * 3) * dt
            f.y += f.vy * dt
            // It lands on the snow already lying there, and joins it.
            var landed = false
            for (j, rect) in colliders.enumerated() {
                guard let edge = top(of: rect, at: f.x), edge > 0 else { continue }
                let surface = edge - depth(on: ids[j], rect: rect, at: f.x)
                if surface >= y0 + f.radius, surface < f.y + f.radius {
                    deposit(0.8 + f.radius * 0.6, on: ids[j], rect: rect, at: f.x)
                    landed = true
                    break
                }
            }
            if landed || f.y - f.radius > size.height || inside(colliders, x: f.x, y: f.y) {
                spent = true
            }
            if spent {
                if flakes.count > wantFlakes { flakes.remove(at: i); continue }
                f = newFlake(anywhere: false)
            }
            flakes[i] = f
            i += 1
        }

        // Hail.
        let wantPellets = scene.hail > 0 ? Int(area * (3 + 20 * scene.hail)) : 0
        while pellets.count < wantPellets { pellets.append(newPellet(slant: slant, anywhere: first)) }
        i = 0
        while i < pellets.count {
            var p = pellets[i]
            let y0 = p.y
            if p.bounces > 0 { p.vy += 2600 * dt }
            p.x += p.vx * dt
            p.y += p.vy * dt
            var spent = p.y - 20 > size.height || p.x < -20 || p.x > size.width + 20
            if p.vy > 0, let hit = landingIndex(x: p.x, from: y0, to: p.y, on: colliders), hit.edge > 0 {
                let edge = hit.edge
                if p.bounces >= 2, rests.count < 90 {
                    // Spent: it lies where it stopped until it melts.
                    rests.append(Rest(id: ids[hit.index], dx: p.x - colliders[hit.index].minX,
                                      radius: p.radius, age: 0, life: rnd(1.8...4.2)))
                }
                if p.bounces < 2 {
                    p.y = edge - 0.5
                    p.vy = -p.vy * rnd(0.26...0.40)
                    p.vx = rnd(-150...150)
                    p.bounces += 1
                } else {
                    spent = true
                }
            }
            if spent {
                if pellets.count > wantPellets { pellets.remove(at: i); continue }
                p = newPellet(slant: slant, anywhere: false)
            }
            pellets[i] = p
            i += 1
        }

        settle(dt: dt, snow: CGFloat(scene.snow), rain: CGFloat(scene.rain))

        rests = rests.compactMap { r in
            guard ids.contains(r.id) else { return nil }
            var r = r
            r.age += dt
            return r.age < r.life ? r : nil
        }

        // Slabs on their way down: they wait for the crack to reach them,
        // then fall, turning, shedding powder, until something stops them.
        chunks = chunks.compactMap { c in
            var c = c
            c.wait -= dt            // below zero it counts the time fallen
            if c.wait > 0 { return c }
            let y0 = c.y
            c.vy += 1050 * dt
            c.vx *= 1 - 0.7 * dt
            c.x += c.vx * dt
            c.y += c.vy * dt
            c.angle += c.spin * dt
            // It pours more than it drops: fine snow streams off it all the way.
            if powder.count < 700, rnd(0...1) < dt * 80 {
                powder.append(Powder(x: c.x + rnd(-c.w / 2...c.w / 2), y: c.y - rnd(0...c.h),
                                     vx: rnd(-14...14) + c.vx * 0.4, vy: c.vy * rnd(0.25...0.6),
                                     radius: rnd(0.6...1.6), age: 0, life: rnd(0.4...1.0)))
            }
            for (j, rect) in colliders.enumerated() where ids[j] != c.origin {
                guard let edge = top(of: rect, at: c.x), edge > 0 else { continue }
                let surface = edge - depth(on: ids[j], rect: rect, at: c.x)
                if surface >= y0 + c.h / 2 - 1, surface < c.y + c.h / 2 {
                    impact(c, on: j, at: surface)
                    return nil
                }
            }
            return c.y - c.h > size.height ? nil : c
        }
        powder = powder.compactMap { p in
            var p = p
            p.age += dt
            guard p.age < p.life else { return nil }
            p.vy += 140 * dt
            p.vx *= 1 - 2.4 * dt
            p.vy *= 1 - 1.6 * dt
            p.x += p.vx * dt
            p.y += p.vy * dt
            return p
        }
    }

    /// Whether anything is loose in the air for the front layer to draw.
    var hasLoose: Bool { !chunks.isEmpty || !powder.isEmpty }

    // MARK: Drawing

    func draw(in context: inout GraphicsContext) {
        context.opacity = Double(onset * onset * (3 - 2 * onset))
        if fog > 0.08 {
            // Fog near enough to see moving: a few broad wisps crossing the
            // page at their own speeds, thicker toward the ground.
            for k in 0..<7 {
                let n = CGFloat(k)
                let radius = 150 + 130 * lump(n * 1.9, 3)
                let speed = 5 + 9 * lump(n * 2.7, 11)
                let span = size.width + radius * 2
                let x = (lump(n * 3.3, 19) * span + clock * speed).truncatingRemainder(dividingBy: span) - radius
                let y = size.height * (0.18 + 0.78 * lump(n * 4.1, 29)) + sin(clock * 0.13 + n * 1.7) * 18
                var wisp = context
                wisp.translateBy(x: x, y: y)
                wisp.scaleBy(x: 1, y: 0.42)
                let thick = fog * (0.05 + 0.07 * y / size.height)
                wisp.fill(Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)),
                          with: .radialGradient(Gradient(colors: [.white.opacity(thick), .white.opacity(thick * 0.5),
                                                                  .white.opacity(0)]),
                                                center: .zero, startRadius: 0, endRadius: radius))
            }
        }
        if flash > 0.02 {
            // Lightning catches the top of everything out in the weather.
            for rect in rects where rect.maxY > 0 && rect.minY < size.height {
                var rim = Path()
                var x = rect.minX + 3
                var started = false
                while x <= rect.maxX - 3 {
                    if let edge = top(of: rect, at: x) {
                        if started { rim.addLine(to: CGPoint(x: x, y: edge - 0.4)) }
                        else { rim.move(to: CGPoint(x: x, y: edge - 0.4)); started = true }
                    }
                    x += 3
                }
                context.stroke(rim, with: .color(Color(red: 0.86, green: 0.90, blue: 1).opacity(Double(min(1, flash)) * 0.75)),
                               lineWidth: 1.6)
            }
        }
        // And every drop in the air with it.
        let lit = 1 + 2.6 * min(1, flash)
        for d in drops {
            let tail = CGPoint(x: d.x - d.vx / d.vy * d.length, y: d.y - d.length)
            let head = CGPoint(x: d.x, y: d.y)
            var path = Path()
            path.move(to: tail)
            path.addLine(to: head)
            context.stroke(path,
                           with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(min(1, d.alpha * lit))]),
                                                 startPoint: tail, endPoint: head),
                           style: StrokeStyle(lineWidth: d.width, lineCap: .round))
        }
        for c in crowns {
            let t = c.age / 0.18
            let w = 3 + 9 * t, h = 1.2 + 1.6 * t
            context.stroke(Path(ellipseIn: CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)),
                           with: .color(.white.opacity(0.42 * (1 - t))), lineWidth: 0.7)
        }
        for s in sprays {
            let fade = 1 - s.age / s.life
            context.fill(Path(ellipseIn: CGRect(x: s.x - s.radius, y: s.y - s.radius,
                                                width: s.radius * 2, height: s.radius * 2)),
                         with: .color(.white.opacity(0.55 * fade)))
        }
        for f in flakes {
            let r = f.radius * 1.5
            let centre = CGPoint(x: f.x, y: f.y)
            context.fill(Path(ellipseIn: CGRect(x: f.x - r, y: f.y - r, width: r * 2, height: r * 2)),
                         with: .radialGradient(Gradient(colors: [.white.opacity(f.alpha), .white.opacity(0)]),
                                               center: centre, startRadius: f.radius * 0.35, endRadius: r))
        }
        for (j, id) in ids.enumerated() {
            guard let pile = piles[id], let deepest = pile.max(), deepest > 0.3 else { continue }
            let rect = rects[j]
            let seed = rect.width
            var crest: [CGPoint] = [], foot: [CGPoint] = []
            let lying = pile.indices.filter { pile[$0] > 0.05 }
            guard let firstLying = lying.first, let lastLying = lying.last else { continue }
            for (i, h) in pile.enumerated() where h > 0.05 {
                let along = CGFloat(i) * Self.bin
                // Each end runs out to nothing, the way a drift feathers.
                let fromEnd = CGFloat(min(i - firstLying, lastLying - i)) * Self.bin
                let feather = min(1, fromEnd * heap / 14) * (2 - min(1, fromEnd * heap / 14))
                let x = min(rect.minX + along, rect.maxX)
                guard let edge = top(of: rect, at: x) else { continue }
                // Snow lies in mounds and hollows, never level: long swells,
                // clumps on them, and a fine roughness on top of both.
                let swell = 0.55 * lump(along / 34, seed) + 0.32 * lump(along / 13, seed + 9)
                          + 0.13 * lump(along / 5, seed + 23)
                let height = h * (0.55 + 0.75 * swell) + min(h, 2) * 0.5 * (lump(along / 3.2, seed + 41) - 0.5)
                crest.append(CGPoint(x: x, y: edge + 0.6 - (max(0.2, height) + 0.6) * feather))
                foot.append(CGPoint(x: x, y: edge + 0.6))
            }
            guard crest.count > 3 else { continue }
            var drift = Path()
            drift.move(to: foot[0])
            drift.addLine(to: crest[0])
            for k in 1..<crest.count {
                let mid = CGPoint(x: (crest[k - 1].x + crest[k].x) / 2, y: (crest[k - 1].y + crest[k].y) / 2)
                drift.addQuadCurve(to: mid, control: crest[k - 1])
            }
            drift.addLine(to: crest[crest.count - 1])
            for point in foot.reversed() { drift.addLine(to: point) }
            drift.closeSubpath()

            let top = rect.minY - deepest * 1.3, base = rect.minY + 1
            context.drawLayer { layer in
                // The shade it throws on the glass under it.
                layer.addFilter(.shadow(color: .black.opacity(0.22), radius: 2.5, y: 1.6))
                // Lit from above; blue in its own shadow toward the foot.
                layer.fill(drift, with: .linearGradient(
                    Gradient(stops: [.init(color: .white, location: 0),
                                     .init(color: Color(red: 0.93, green: 0.96, blue: 1), location: 0.55),
                                     .init(color: Color(red: 0.74, green: 0.82, blue: 0.95), location: 1)]),
                    startPoint: CGPoint(x: rect.midX, y: top),
                    endPoint: CGPoint(x: rect.midX, y: base)))
            }
            // The hollows between the mounds sit in soft shadow, and a few
            // crystals catch the light.
            context.drawLayer { layer in
                layer.clip(to: drift)
                layer.addFilter(.blur(radius: 1.6))
                var n = 0
                var along: CGFloat = 6
                while along < rect.width - 6 {
                    let r = 2.2 + 3.4 * lump(CGFloat(n) * 1.7, seed + 57)
                    let x = rect.minX + along
                    let depth = self.depth(on: id, rect: rect, at: x)
                    if depth > 2.5, lump(CGFloat(n) * 0.9, seed + 71) > 0.45 {
                        let y = rect.minY - depth * (0.15 + 0.4 * lump(CGFloat(n) * 2.3, seed + 83))
                        layer.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r * 0.55, width: r * 2, height: r * 1.1)),
                                   with: .color(Color(red: 0.62, green: 0.72, blue: 0.90).opacity(0.28)))
                    }
                    along += 7 + 9 * lump(CGFloat(n) * 3.1, seed + 97)
                    n += 1
                }
            }
        }
        for b in beads {
            guard let j = ids.firstIndex(of: b.id),
                  let edge = bottom(of: rects[j], at: rects[j].minX + b.dx) else { continue }
            // A bead swelling under the edge, drawn out longer as it fills.
            let g = min(1, b.grown)
            let w = b.size * (0.55 + 0.45 * g), h = b.size * (0.5 + 1.5 * g * g)
            let x = rects[j].minX + b.dx
            let body = Path(ellipseIn: CGRect(x: x - w, y: edge - h * 0.35, width: w * 2, height: h * 1.7))
            context.fill(body, with: .color(.white.opacity(0.30)))
            context.fill(Path(ellipseIn: CGRect(x: x - w * 0.45, y: edge + h * 0.55, width: w * 0.7, height: w * 0.7)),
                         with: .color(.white.opacity(0.75)))
        }
        for d in drips {
            let stretch = d.size * (1.6 + d.vy * 0.012)
            context.fill(Path(ellipseIn: CGRect(x: d.x - d.size * 0.5, y: d.y - stretch,
                                                width: d.size, height: stretch)),
                         with: .linearGradient(Gradient(colors: [.white.opacity(0.05), .white.opacity(0.7)]),
                                               startPoint: CGPoint(x: d.x, y: d.y - stretch),
                                               endPoint: CGPoint(x: d.x, y: d.y)))
        }
        for r in rests {
            guard let j = ids.firstIndex(of: r.id),
                  let edge = top(of: rects[j], at: rects[j].minX + r.dx) else { continue }
            let left = min(1, (r.life - r.age) / 0.7)
            let radius = r.radius * (0.4 + 0.6 * left)
            let x = rects[j].minX + r.dx
            context.fill(Path(ellipseIn: CGRect(x: x - radius, y: edge - radius * 1.7,
                                                width: radius * 2, height: radius * 2)),
                         with: .color(Color(red: 0.93, green: 0.96, blue: 1).opacity(0.9 * left)))
        }
        for p in pellets {
            if p.bounces == 0 {
                var streak = Path()
                streak.move(to: CGPoint(x: p.x - p.vx * 0.012, y: p.y - p.vy * 0.012))
                streak.addLine(to: CGPoint(x: p.x, y: p.y))
                context.stroke(streak, with: .color(.white.opacity(0.14)),
                               style: StrokeStyle(lineWidth: p.radius, lineCap: .round))
            }
            context.fill(Path(ellipseIn: CGRect(x: p.x - p.radius, y: p.y - p.radius,
                                                width: p.radius * 2, height: p.radius * 2)),
                         with: .color(Color(red: 0.93, green: 0.96, blue: 1).opacity(0.9)))
        }
    }

    /// What has broken loose, drawn above everything on the screen: the
    /// slabs falling past the page and the powder around them. `shift` moves
    /// from this layer's own canvas to the one drawing.
    func drawFront(in context: inout GraphicsContext, shift: CGPoint) {
        context.translateBy(x: shift.x, y: shift.y)
        for p in powder {
            let fade = 1 - p.age / p.life
            let r = p.radius * (1 + 1.4 * p.age / p.life)
            context.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                         with: .radialGradient(Gradient(colors: [.white.opacity(0.6 * fade), .white.opacity(0)]),
                                               center: CGPoint(x: p.x, y: p.y), startRadius: 0, endRadius: r))
        }
        for c in chunks {
            // Not a solid thing: a clot of loose snow, tight as it lets go
            // and coming apart as it falls, smeared by its own speed.
            let fallen = max(0, -c.wait)
            let loosen = 1 + fallen * 1.25
            let smear = 1 + c.vy / 520
            let grains = min(48, max(16, Int(c.w * c.h / 1.8)))
            let ca = cos(c.angle), sa = sin(c.angle)
            // The haze that holds the grains together.
            // Most of what the eye sees is the plume: a soft white body,
            // drawn out upward into the veil it leaves behind.
            let hw = c.w * 0.6 * loosen, hh = max(c.h, 4) * 0.8 * loosen * smear
            let tail = min(70, c.vy * 0.085)
            var plume = context
            plume.translateBy(x: c.x, y: c.y - tail * 0.45)
            plume.scaleBy(x: 1, y: (hh + tail * 0.55) / hw)
            plume.fill(Path(ellipseIn: CGRect(x: -hw, y: -hw, width: hw * 2, height: hw * 2)),
                       with: .radialGradient(Gradient(colors: [.white.opacity(0.62 / loosen),
                                                               .white.opacity(0.22 / loosen), .white.opacity(0)]),
                                             center: .zero, startRadius: 0, endRadius: hw))
            for k in 0..<grains {
                let n = CGFloat(k)
                let ox = (lump(n * 1.71, c.seed) - 0.5) * c.w * loosen
                let oy = (lump(n * 2.93, c.seed + 5) - 0.5) * c.h * loosen
                // The lighter grains are left behind, above.
                let lag = lump(n * 0.57, c.seed + 17) * fallen * c.vy * 0.10
                let x = c.x + ox * ca - oy * sa
                let y = c.y + ox * sa + oy * ca - lag
                let r = 0.55 + 1.15 * lump(n * 0.77, c.seed + 9)
                context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r * smear, width: r * 2, height: r * 2 * smear)),
                             with: .radialGradient(Gradient(colors: [.white.opacity(0.8), .white.opacity(0)]),
                                                   center: CGPoint(x: x, y: y), startRadius: r * 0.2, endRadius: r * smear))
            }
        }
    }
}
