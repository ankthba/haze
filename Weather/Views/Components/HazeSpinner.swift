//
//  HazeSpinner.swift
//  Weather
//
//  The app's own indeterminate indicator, in place of the system's grey
//  pinwheel. A warm sun climbs out of one horizon, crosses a dotted dial the
//  way a reading crosses a chart axis, and sets into the other, dragging a
//  short band of daylight behind it.
//
//  Two inks, not one: the dial and the horizon are hairlines in the surface's
//  own colour, and only the sun is warm. That's what keeps it from reading as
//  a progress ring with a bead on it.
//
//  Motion comes from a `TimelineView` rather than a repeating animation, so
//  the position is a pure function of the clock: it survives re-renders, and
//  it simply stops, at noon, when Reduce Motion is on.
//

import SwiftUI

struct HazeSpinner: View {
    /// Width of the dial. The view is a little over half this tall.
    var size: CGFloat = 24
    /// Hairline ink for the dial and the horizon, on whatever sits behind it.
    var ink: Color = .white
    /// The sun. Warm by default, over any sky.
    var sun: Color = Color(hex: 0xFFD8A2)
    /// Seconds for one horizon-to-horizon crossing.
    var period: Double = 2.4
    /// Hold the sun at a given point of its crossing (0 = first horizon,
    /// 0.5 = noon) instead of letting the clock drive it. A pull-to-refresh
    /// hands the finger's own progress here, so the reader raises it themselves.
    var phase: Double? = nil

    /// How much of the crossing stays lit behind the sun.
    private let litSpan = 0.3

    private var prefs = UIPrefs.shared

    /// The sun rides *inside* the box, so the dial is inset from both edges by
    /// the sun's own radius and the horizon lands exactly halfway down.
    private var sunRadius: CGFloat { max(2, size * 0.085) }
    private var sweep: CGFloat { size / 2 - sunRadius }
    private var horizonY: CGFloat { size / 2 }
    private var height: CGFloat { size / 2 + 2 }

    /// The height a spinner of a given width occupies, for callers that need
    /// to reserve or centre the space themselves.
    static func height(for size: CGFloat) -> CGFloat { size / 2 + 2 }

    var body: some View {
        TimelineView(.animation(paused: prefs.reduceMotion || phase != nil)) { context in
            let walked = phase ?? (prefs.reduceMotion ? 0.5 : clock(context.date))

            ZStack {
                dial
                daylight(behind: walked)
                horizon
                disc(at: walked)
            }
            .frame(width: size, height: height)
        }
        .frame(width: size, height: height)
        .accessibilityHidden(true)
    }

    private func clock(_ date: Date) -> Double {
        date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: period) / period
    }

    /// The whole day's path, graduated like an axis rather than drawn as a ring.
    /// The dots carry the figure when the sun is at the far end of it, so they
    /// need enough weight to read against a bright sky, not just a dark one.
    private var dial: some View {
        dome.stroke(ink.opacity(0.45),
                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round,
                                       dash: [0.01, max(3, size * 0.145)]))
    }

    /// The stretch just crossed, fading out behind the sun.
    private func daylight(behind walked: Double) -> some View {
        let from = max(0, walked - litSpan)
        return dome
            .trim(from: from, to: walked)
            .stroke(AngularGradient(colors: [sun.opacity(0), sun.opacity(0.9)],
                                    center: UnitPoint(x: 0.5, y: horizonY / height),
                                    startAngle: .degrees(180 + 180 * from),
                                    endAngle: .degrees(180 + 180 * walked)),
                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
    }

    /// A rule that fades out at both ends, the way a hairline in the magazine
    /// stops short of the margin.
    private var horizon: some View {
        Rectangle()
            .fill(LinearGradient(colors: [ink.opacity(0), ink.opacity(0.4), ink.opacity(0)],
                                 startPoint: .leading, endPoint: .trailing))
            // Spanning the dome's feet, not the whole box: a rule that runs
            // past the ends of the arc reads as a strikethrough.
            .frame(width: sweep * 2 + sunRadius, height: 0.75)
            .position(x: size / 2, y: horizonY)
    }

    /// The sun, with a soft bloom, clipped at the horizon so it genuinely
    /// rises and sets instead of sliding along the line.
    private func disc(at walked: Double) -> some View {
        let angle = Angle.degrees(180 + 180 * walked)
        let x = size / 2 + sweep * cos(angle.radians)
        let y = horizonY + sweep * sin(angle.radians)
        // Half-risen is dimmer than noon, the way low sun is.
        let risen = min(1, min(walked, 1 - walked) / 0.12)
        let bloom = sunRadius * 3.4

        return ZStack {
            Circle()
                .fill(RadialGradient(colors: [sun.opacity(0.45), sun.opacity(0)],
                                     center: .center,
                                     startRadius: sunRadius * 0.5,
                                     endRadius: bloom))
                .frame(width: bloom * 2, height: bloom * 2)
            Circle()
                .fill(sun)
                .frame(width: sunRadius * 2, height: sunRadius * 2)
        }
        .opacity(0.5 + 0.5 * risen)
        .position(x: x, y: y)
        .clipShape(SkyAbove(horizon: horizonY))
    }

    /// The upper half of a circle, drawn first horizon to second.
    private var dome: Path {
        Path { path in
            path.addArc(center: CGPoint(x: size / 2, y: horizonY),
                        radius: sweep,
                        startAngle: .degrees(180),
                        endAngle: .degrees(360),
                        clockwise: false)
        }
    }

    /// Everything above the horizon, and generously wide, so a low sun loses
    /// its bottom half without its bloom being squared off at the sides.
    private struct SkyAbove: Shape {
        let horizon: CGFloat

        func path(in rect: CGRect) -> Path {
            Path(CGRect(x: rect.minX - rect.width,
                        y: rect.minY - rect.height,
                        width: rect.width * 3,
                        height: rect.height + horizon))
        }
    }
}

/// A spinner with a line of type beside it, for rows that explain the wait.
struct HazeSpinnerLabel: View {
    let text: String
    var ink: Color = .white

    var body: some View {
        HStack(spacing: 10) {
            HazeSpinner(size: 26, ink: ink)
            Text(text)
                .font(.serif(.subheadline))
                .foregroundStyle(ink.opacity(0.6))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

#Preview {
    VStack(spacing: 0) {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x3D86E6), Color(hex: 0xBCD7F1)],
                           startPoint: .top, endPoint: .bottom)
            VStack(spacing: 34) {
                HazeSpinner(size: 44, ink: .white.opacity(0.85))
                HazeSpinner(size: 30)
                HazeSpinnerLabel(text: "Searching…")
            }
        }
        ZStack {
            Color(hex: 0x10151E)
            HazeSpinner(size: 34, ink: .white.opacity(0.7))
        }
        .frame(height: 120)
    }
    .ignoresSafeArea()
}
