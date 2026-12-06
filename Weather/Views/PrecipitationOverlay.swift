//
//  PrecipitationOverlay.swift
//  Weather
//
//  The nearest precipitation, drawn over the page: the drops close enough to
//  land on things. Rain breaks into a small splash on the top edge of any
//  glass surface it meets, hail bounces off it, and snow settles there for a
//  moment before it melts. The far sheets behind the page are the shader's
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

extension EnvironmentValues {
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
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if catchesRain { PrecipColliders.shared.rects[id] = frame }
            }
            .onDisappear { PrecipColliders.shared.rects[id] = nil }
    }
}

extension View {
    func rainCollider() -> some View { modifier(RainCollider()) }
}

struct PrecipitationOverlay: View {
    let scene: SkyScene
    @State private var sim = PrecipSim()
    /// Stays on a moment after the fall stops, so the last of it fades out
    /// instead of vanishing.
    @State private var lingering = false

    var body: some View {
        content
            .task(id: scene.hasFall) {
                if scene.hasFall {
                    lingering = true
                } else {
                    try? await Task.sleep(for: .seconds(1.2))
                    if !Task.isCancelled { lingering = false }
                }
            }
    }

    @ViewBuilder private var content: some View {
        if (scene.hasFall || lingering) && !SkyWeatherLayer.isStill {
            // (The shader draws the many far drops; these are the few near ones.)
            GeometryReader { geo in
                let origin = geo.frame(in: .global).origin
                TimelineView(.animation) { timeline in
                    let colliders = PrecipColliders.shared.rects.values.map {
                        $0.offsetBy(dx: -origin.x, dy: -origin.y)
                    }
                    Canvas { context, size in
                        sim.step(to: timeline.date, size: size, scene: scene, colliders: colliders)
                        sim.draw(in: &context)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }
}

/// The particles. A reference type the Canvas steps and draws each frame, so
/// no SwiftUI state changes sixty times a second.
nonisolated final class PrecipSim {
    private struct Drop { var x, y, vx, vy, length, alpha, width: CGFloat }
    private struct Spray { var x, y, vx, vy, age, life, radius: CGFloat }
    private struct Crown { var x, y, age: CGFloat }
    private struct Flake { var x, y, vy, radius, phase, alpha: CGFloat; var settled: CGFloat = -1 }
    private struct Pellet { var x, y, vx, vy, radius: CGFloat; var bounces = 0 }

    private var drops: [Drop] = []
    private var sprays: [Spray] = []
    private var crowns: [Crown] = []
    private var flakes: [Flake] = []
    private var pellets: [Pellet] = []
    private var last: Date?
    private var clock: CGFloat = 0
    private var size: CGSize = .zero
    /// How far the fall has come on: it arrives and leaves over a second or
    /// so, never all at once.
    private var onset: CGFloat = 0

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

    private func inside(_ colliders: [CGRect], x: CGFloat, y: CGFloat) -> Bool {
        colliders.contains { $0.insetBy(dx: 2, dy: 3).contains(CGPoint(x: x, y: y)) }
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

    func step(to date: Date, size newSize: CGSize, scene: SkyScene, colliders: [CGRect]) {
        let dt = CGFloat(min(max(date.timeIntervalSince(last ?? date), 0), 1.0 / 20.0))
        let first = last == nil || newSize != size
        last = date
        size = newSize
        clock += dt
        guard size.width > 0, size.height > 0 else { return }
        onset = scene.hasFall ? min(1, onset + dt / 1.3) : max(0, onset - dt / 0.9)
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
            if let edge = landing(x: d.x, from: y0, to: d.y, on: colliders) {
                if edge > 0 { splash(x: d.x, y: edge, strength: 0.7 + 0.3 * d.vy / 1350) }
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

        // Snow.
        let wantFlakes = scene.snow > 0 ? Int(area * (14 + 60 * scene.snow)) : 0
        while flakes.count < wantFlakes { flakes.append(newFlake(anywhere: first)) }
        i = 0
        while i < flakes.count {
            var f = flakes[i]
            var spent = false
            if f.settled >= 0 {
                f.settled += dt
                // A surface that moves takes its snow with it, in effect.
                spent = f.settled > 1.8 || !colliders.contains { top(of: $0, at: f.x).map { abs($0 - f.y - f.radius * 0.4) < 6 } ?? false }
            } else {
                let y0 = f.y
                f.x += (sin(f.phase + clock * 1.3) * 14 + f.vy * slant * 3) * dt
                f.y += f.vy * dt
                if let edge = landing(x: f.x, from: y0 + f.radius, to: f.y + f.radius, on: colliders), edge > 0 {
                    f.y = edge - f.radius * 0.4
                    f.settled = 0
                } else if f.y - f.radius > size.height || inside(colliders, x: f.x, y: f.y) {
                    spent = true
                }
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
            if p.vy > 0, let edge = landing(x: p.x, from: y0, to: p.y, on: colliders), edge > 0 {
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
    }

    // MARK: Drawing

    func draw(in context: inout GraphicsContext) {
        context.opacity = Double(onset * onset * (3 - 2 * onset))
        for d in drops {
            let tail = CGPoint(x: d.x - d.vx / d.vy * d.length, y: d.y - d.length)
            let head = CGPoint(x: d.x, y: d.y)
            var path = Path()
            path.move(to: tail)
            path.addLine(to: head)
            context.stroke(path,
                           with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(d.alpha)]),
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
            let fade = f.settled >= 0 ? max(0, 1 - f.settled / 1.8) : 1
            let r = f.radius * 1.5
            let centre = CGPoint(x: f.x, y: f.y)
            context.fill(Path(ellipseIn: CGRect(x: f.x - r, y: f.y - r, width: r * 2, height: r * 2)),
                         with: .radialGradient(Gradient(colors: [.white.opacity(f.alpha * fade), .white.opacity(0)]),
                                               center: centre, startRadius: f.radius * 0.35, endRadius: r))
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
}
