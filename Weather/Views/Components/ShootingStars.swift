//
//  ShootingStars.swift
//  Weather
//
//  Now and then on a clear night, one crosses. Rare enough to be a small piece
//  of luck, and drawn the way they look: a hair of light that brightens as it
//  goes, flares just before the end, and leaves a trail that fades where it
//  lies rather than following along. Slower than a real one, which would be
//  gone before you had looked up from the temperature.
//
//  Nothing runs between them. The canvas ticks only while one is in the sky.
//

import SwiftUI

struct ShootingStars: View {
    /// How starry it is, 0 to 1. Under cloud or before dark there are none.
    let stars: Double

    private struct Meteor {
        /// Where it appears, as a fraction of the sky, and where it's headed.
        var start: UnitPoint
        var angle: Double
        /// Points covered, and how long that takes.
        var length: Double
        var duration: Double
        /// 0 faint, 1 a fireball.
        var magnitude: Double
        /// Seconds for the trail to fade behind it.
        var linger: Double
        var began = Date()

        var life: Double { duration + linger * 4 }

        static func random() -> Meteor {
            // Squared, so the bright ones are the exception.
            let magnitude = pow(Double.random(in: 0...1), 2)
            let slope = Double.random(in: 22...68)
            let leftward = Bool.random()
            return Meteor(
                start: UnitPoint(x: leftward ? .random(in: 0.35...1.0) : .random(in: 0...0.65),
                                 y: .random(in: 0.02...0.24)),
                angle: (leftward ? 180 - slope : slope) * .pi / 180,
                length: .random(in: 210...300) + 120 * magnitude,
                duration: .random(in: 0.85...1.15) + 0.3 * magnitude,
                magnitude: magnitude,
                linger: 0.26 + 0.2 * magnitude)
        }
    }

    @State private var meteor: Meteor?

    /// Seconds between them.
    private static var wait: ClosedRange<Double> {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-hazeMeteors") { return 1...2 }
        #endif
        return 50...160
    }

    var body: some View {
        ZStack {
            if let meteor {
                TimelineView(.animation) { timeline in
                    Canvas { context, size in
                        Self.draw(meteor, at: timeline.date, strength: min(1, stars), in: &context, size: size)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: stars > 0.35) {
            meteor = nil
            guard stars > 0.35 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double.random(in: Self.wait)))
                guard !Task.isCancelled else { return }
                let next = Meteor.random()
                meteor = next
                try? await Task.sleep(for: .seconds(next.life))
                meteor = nil
            }
        }
    }

    /// The path in short lengths, each as bright as the meteor was when it
    /// passed there, less however long ago that was.
    private static func draw(_ meteor: Meteor, at date: Date, strength: Double,
                             in context: inout GraphicsContext, size: CGSize) {
        let t = date.timeIntervalSince(meteor.began)
        guard t >= 0, t < meteor.life else { return }
        let origin = CGPoint(x: size.width * meteor.start.x, y: size.height * meteor.start.y)
        let step = CGVector(dx: cos(meteor.angle) * meteor.length, dy: sin(meteor.angle) * meteor.length)
        func point(_ p: Double) -> CGPoint { CGPoint(x: origin.x + step.dx * p, y: origin.y + step.dy * p) }
        /// Its light curve: up slowly, a flare at four fifths, then out.
        func light(_ p: Double) -> Double {
            let rise = pow(min(p / 0.78, 1), 1.4)
            let fall = p < 0.86 ? 1 : max(0, 1 - (p - 0.86) / 0.14)
            return (0.12 + 0.88 * rise) * fall
        }

        let head = min(t / meteor.duration, 1)
        let peak = (0.62 + 0.38 * meteor.magnitude) * strength
        let width = 1.1 + 0.8 * meteor.magnitude
        let pieces = 72
        context.blendMode = .plusLighter
        for i in 0..<pieces {
            let a = Double(i) / Double(pieces), b = min(Double(i + 1) / Double(pieces), head)
            guard a < head else { break }
            let age = t - a * meteor.duration
            let glow = light(a) * exp(-age / meteor.linger) * peak
            guard glow > 0.004 else { continue }
            var piece = Path()
            piece.move(to: point(a))
            piece.addLine(to: point(b))
            // White hot at the front, cooling to a faint blue-green behind.
            let cooled = min(age / (meteor.linger * 2), 1)
            context.stroke(piece, with: .color(Color(red: 1 - 0.30 * cooled, green: 1 - 0.06 * cooled, blue: 1)
                                                .opacity(glow)),
                           style: StrokeStyle(lineWidth: width * (0.35 + 0.65 * light(a)), lineCap: .butt))
        }
        // Only a bright one has any bloom, and only at the flare.
        if head < 1, meteor.magnitude > 0.3 {
            let glow = light(head) * peak * 0.3, r = 3 + 3 * meteor.magnitude, c = point(head)
            context.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                         with: .radialGradient(Gradient(colors: [.white.opacity(glow), .white.opacity(0)]),
                                               center: c, startRadius: 0, endRadius: r))
        }
    }
}
