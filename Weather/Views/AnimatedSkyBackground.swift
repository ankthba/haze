//
//  AnimatedSkyBackground.swift
//  Weather
//
//  A soft, quiet sky: a smooth vertical gradient whose palette shifts with the
//  weather condition and the time of day (night → dawn → day → dusk), plus one
//  gentle radial glow for depth. The main sky can also carry rendered weather
//  (SkyWeatherLayer): cloud, rain and snow drawn between the glow and the haze.
//

import SwiftUI

enum DayPhase {
    case night, dawn, day, dusk

    /// Derive the phase from the current moment relative to sunrise/sunset.
    static func current(now: Date, sunrise: Date?, sunset: Date?, isDay: Bool) -> DayPhase {
        guard let sunrise, let sunset else { return isDay ? .day : .night }
        let dawnStart = sunrise.addingTimeInterval(-60 * 60)
        let dawnEnd = sunrise.addingTimeInterval(75 * 60)
        let duskStart = sunset.addingTimeInterval(-75 * 60)
        let duskEnd = sunset.addingTimeInterval(50 * 60)

        if now < dawnStart || now > duskEnd { return .night }
        if now <= dawnEnd { return .dawn }
        if now >= duskStart { return .dusk }
        return .day
    }
}

/// The single source of truth for the sky gradient — a clear-sky palette per
/// time-of-day phase, nudged toward the weather's mood colour. Shared so the app
/// background and the widget snapshot produce the *same* colours.
enum SkyPalette {
    static func clearPalette(_ phase: DayPhase) -> [UInt] {
        switch phase {
        case .night: return [0x0A1230, 0x152149, 0x223560]
        case .dawn:  return [0xF3B58C, 0xDCA7BA, 0x96B8E2]
        case .day:   return [0x3D86E6, 0x68A4E8, 0xBCD7F1]
        case .dusk:  return [0x1E376B, 0x73557F, 0xE89A63]
        }
    }

    static func mood(_ kind: WeatherCondition.Kind) -> (UInt, Double) {
        switch kind {
        case .clear, .mainlyClear, .unknown:
            return (0x000000, 0)
        case .partlyCloudy:
            return (0x9AA6B4, 0.16)
        case .overcast, .fog:
            return (0x8C949D, 0.50)
        case .drizzle, .rain, .showers, .freezingRain:
            return (0x515E6B, 0.55)
        case .snow, .snowGrains, .snowShowers:
            return (0xB3BDC9, 0.40)
        case .thunderstorm, .thunderstormHail:
            return (0x2B3440, 0.72)
        }
    }

    /// Linear blend of two hex colours, returned as a hex value.
    static func mixHex(_ a: UInt, _ b: UInt, _ t: Double) -> UInt {
        let t = min(max(t, 0), 1)
        func chan(_ v: UInt, _ shift: UInt) -> Double { Double((v >> shift) & 0xFF) }
        let r = chan(a, 16) + (chan(b, 16) - chan(a, 16)) * t
        let g = chan(a, 8) + (chan(b, 8) - chan(a, 8)) * t
        let bl = chan(a, 0) + (chan(b, 0) - chan(a, 0)) * t
        return (UInt(r.rounded()) << 16) | (UInt(g.rounded()) << 8) | UInt(bl.rounded())
    }

    /// A colour read off a ramp of (sun elevation in degrees, colour) keys.
    static func ramp(_ x: Double, _ keys: [(Double, UInt)]) -> UInt {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if x <= first.0 { return first.1 }
        if x >= last.0 { return last.1 }
        for i in 1..<keys.count where x <= keys[i].0 {
            let (a, b) = (keys[i - 1], keys[i])
            return mixHex(a.1, b.1, (x - a.0) / (b.0 - a.0))
        }
        return last.1
    }

    /// The clear sky (top → bottom) with the sun at this height: night, the
    /// three twilights, the warm horizon of a low sun, and a blue that
    /// deepens as the sun climbs. Continuous, so the sky moves through the
    /// day instead of stepping between four looks.
    static func clearStops(sun: SunEstimate) -> [UInt] {
        let e = sun.elevation
        let top = ramp(e, [(-18, 0x0A1230), (-12, 0x0C1638), (-6, 0x17295F), (-3, 0x1E376B),
                           (0, 0x2F4E8C), (4, 0x3F6DB4), (10, 0x3F7FD6), (25, 0x3D86E6), (60, 0x2C74DE)])
        var mid = ramp(e, [(-18, 0x152149), (-12, 0x1B2A5C), (-6, 0x3F4C86), (-3, 0x73557F),
                           (0, 0x9A7E9C), (4, 0x9DB2D2), (10, 0x7BAEE6), (25, 0x68A4E8), (60, 0x5A9AE8)])
        var bottom = ramp(e, [(-18, 0x223560), (-12, 0x3A4A7E), (-6, 0x9A6E86), (-3, 0xE89A63),
                              (0, 0xF4AC6E), (4, 0xF2CDA2), (10, 0xD6E0EC), (25, 0xBCD7F1), (60, 0xB2D2F2)])
        if sun.morning {
            // Mornings run pinker and cooler than evenings.
            let w = 1 - SunEstimate.smooth(4, 12, abs(e))
            mid = mixHex(mid, 0xDCA7BA, 0.20 * w)
            bottom = mixHex(bottom, 0xF3B9B0, 0.28 * w)
        }
        return [top, mid, bottom]
    }

    /// The gradient for this moment and condition. The weather's mood colour
    /// dims with the daylight, so an overcast night is dark, not grey.
    static func gradientHexes(sun: SunEstimate, kind: WeatherCondition.Kind) -> [UInt] {
        let base = clearStops(sun: sun)
        let (moodColor, strength) = mood(kind)
        guard strength > 0 else { return base }
        let lit = mixHex(mixHex(moodColor, 0x000000, 0.70), moodColor, sun.daylight)
        return base.map { mixHex($0, lit, strength) }
    }

    /// The full gradient (top → bottom) for a phase + condition, as hex stops.
    static func gradientHexes(phase: DayPhase, kind: WeatherCondition.Kind) -> [UInt] {
        let base = clearPalette(phase)
        let (moodColor, strength) = mood(kind)
        guard strength > 0 else { return base }
        return base.map { mixHex($0, moodColor, strength) }
    }
}

/// Where the sun is, estimated from nothing but today's sunrise and sunset:
/// enough to colour a sky by, with no ephemeris. The length of the day gives
/// the height of noon, and the sun moves on a sine between the two horizons
/// and sinks at the same rate after it sets.
struct SunEstimate: Equatable {
    /// Degrees above the horizon; negative once it has set.
    var elevation: Double
    /// 0 at sunrise … 1 at sunset, clamped outside the day.
    var dayFraction: Double
    /// Nearer sunrise than sunset.
    var morning: Bool

    static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// 0 in full night … 1 in full daylight.
    var daylight: Double { Self.smooth(-8, 6, elevation) }
    /// 0 by day … 1 once the stars are out.
    var darkness: Double { Self.smooth(-5, -14, elevation) }

    init(now: Date, sunrise: Date?, sunset: Date?, isDay: Bool) {
        guard let sunrise, let sunset, sunset > sunrise else {
            elevation = isDay ? 35 : -30
            dayFraction = 0.5
            morning = false
            return
        }
        let length = sunset.timeIntervalSince(sunrise)
        let noon = min(max(25 + (length / 3600 - 9) * 7.5, 12), 88) * .pi / 180
        if now >= sunrise && now <= sunset {
            let f = now.timeIntervalSince(sunrise) / length
            elevation = asin(sin(noon) * sin(.pi * f)) * 180 / .pi
            dayFraction = f
            morning = f < 0.5
        } else {
            let sinceSet = abs(now.timeIntervalSince(sunset))
            let toRise = min(abs(now.timeIntervalSince(sunrise)),
                             abs(now.timeIntervalSince(sunrise.addingTimeInterval(86_400))))
            let rate = sin(noon) * .pi / length * 180 / .pi      // degrees a second
            elevation = max(-40, -rate * min(sinceSet, toRise))
            morning = toRise < sinceSet
            dayFraction = morning ? 0 : 1
        }
    }

    /// Where the sun sits on the screen: it rises on the left and sets on
    /// the right, and the page looks out toward the horizon, so a sun more
    /// than thirty degrees up has climbed out of the top of the frame and
    /// only its glow reaches down. Below the horizon it stays where it set.
    var point: UnitPoint {
        let x = 0.14 + 0.72 * dayFraction
        let y = elevation >= 0 ? max(-0.18, 0.50 - 0.55 * elevation / 30)
                               : 0.50 + min(0.2, -elevation * 0.02)
        return UnitPoint(x: x, y: y)
    }

    /// The moon's place: nothing here knows the real one, so it keeps the
    /// corner the night glow has always had.
    static let moonPoint = UnitPoint(x: 0.72, y: 0.18)
}

/// Debug builds can put the sky at another time of day, to look at one that
/// isn't happening right now:
/// `defaults write <bundle id> debug_sky_time dawn` (or day, dusk, night).
/// Release builds always get the real moment back.
enum SkyDebug {
    static func now(_ now: Date, sunrise: Date?, sunset: Date?) -> Date {
        #if DEBUG
        if let name = UserDefaults.standard.string(forKey: "debug_sky_time"),
           let sunrise, let sunset {
            switch name {
            case "predawn": return sunrise.addingTimeInterval(-35 * 60)
            case "sunrise": return sunrise.addingTimeInterval(2 * 60)
            case "morning": return sunrise.addingTimeInterval(80 * 60)
            case "afternoon": return sunset.addingTimeInterval(-110 * 60)
            case "golden": return sunset.addingTimeInterval(-28 * 60)
            case "sunset": return sunset.addingTimeInterval(-2 * 60)
            case "twilight": return sunset.addingTimeInterval(22 * 60)
            case "lastlight": return sunset.addingTimeInterval(55 * 60)
            case "dawn":  return sunrise.addingTimeInterval(15 * 60)
            case "day":   return sunrise.addingTimeInterval(sunset.timeIntervalSince(sunrise) / 2)
            case "dusk":  return sunset.addingTimeInterval(-15 * 60)
            case "night": return sunset.addingTimeInterval(4 * 3600)
            default: break
            }
        }
        #endif
        return now
    }
}

/// Everything under the weather: the gradient, the sun's and moon's glow and
/// the haze, as plain numbers, so one sky can be eased into another.
struct SkyLook: Equatable {
    var top: UInt = 0x3D86E6, mid: UInt = 0x68A4E8, bottom: UInt = 0xBCD7F1
    var glow: UInt = 0xFFF3D2
    var glowOpacity = 0.0
    var sunX = 0.5, sunY = 0.2
    var moonOpacity = 0.0
    var haze: UInt = 0xFFFFFF
    var hazeStrength = 0.1

    func blended(to o: SkyLook, _ t: Double) -> SkyLook {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        return SkyLook(top: SkyPalette.mixHex(top, o.top, t), mid: SkyPalette.mixHex(mid, o.mid, t),
                       bottom: SkyPalette.mixHex(bottom, o.bottom, t),
                       glow: SkyPalette.mixHex(glow, o.glow, t),
                       glowOpacity: mix(glowOpacity, o.glowOpacity),
                       sunX: mix(sunX, o.sunX), sunY: mix(sunY, o.sunY),
                       moonOpacity: mix(moonOpacity, o.moonOpacity),
                       haze: SkyPalette.mixHex(haze, o.haze, t),
                       hazeStrength: mix(hazeStrength, o.hazeStrength))
    }
}

struct SkyBackground: View {
    private let given: WeatherCondition
    let now: Date
    let sunrise: Date?
    let sunset: Date?
    /// The weather to draw over the gradient (cloud, fog, lightning, far rain
    /// and snow). Nil by default, so sheets and small surfaces keep the plain
    /// sky and only one shader runs.
    let scene: SkyScene?
    /// The app's one main sky: it is carried from each reading to the next by
    /// SkyStage instead of being redrawn, so nothing about it ever cuts.
    let live: Bool
    /// Nothing to show just now (the next place is still loading): the main
    /// sky stays as it was.
    let hold: Bool
    /// The sky as it is, without the scrim that deepens it for white type to
    /// be read over: for the icons, which carry one word and no small print.
    let bare: Bool
    /// What carries a live sky along: the app's one, unless a page has a sky
    /// of its own (What's New).
    let stage: SkyStage

    init(condition: WeatherCondition, now: Date, sunrise: Date?, sunset: Date?,
         scene: SkyScene? = nil, live: Bool = false, hold: Bool = false, bare: Bool = false,
         stage: SkyStage = .shared) {
        self.stage = stage
        self.bare = bare
        self.live = live
        self.hold = hold
        self.given = condition
        self.now = SkyDebug.now(now, sunrise: sunrise, sunset: sunset)
        self.sunrise = sunrise
        self.sunset = sunset
        self.scene = scene
    }

    /// The condition on show. Debug builds can force one to look at a sky
    /// that isn't happening anywhere right now:
    /// `defaults write <bundle id> debug_sky_code -int 95` (a WMO code).
    private var condition: WeatherCondition {
        #if DEBUG
        // (Read as a number however it was written: a launch argument arrives as text.)
        if UserDefaults.standard.object(forKey: "debug_sky_code") != nil {
            let code = UserDefaults.standard.integer(forKey: "debug_sky_code")
            return WeatherCondition(code: code, isDay: given.isDay)
        }
        #endif
        return given
    }

    private var phase: DayPhase {
        DayPhase.current(now: now, sunrise: sunrise, sunset: sunset, isDay: condition.isDay)
    }

    private var sun: SunEstimate {
        SunEstimate(now: now, sunrise: sunrise, sunset: sunset, isDay: condition.isDay)
    }

    @Environment(\.weatherPaused) private var weatherPaused

    /// The sky is on its way to a new reading.
    @State private var turning = false

    private struct SkyTarget: Equatable {
        var look: SkyLook
        var scene: SkyScene?
    }

    var body: some View {
        if live {
            let still = SkyWeatherLayer.isStill
            // Every frame the display has (120 a second on ProMotion) while
            // anything quick is on screen: rain, snow, hail, lightning, or the
            // sky turning into another (the first seconds after launch count). A calm
            // sky only drifts, so it rests at thirty.
            let quick = turning || scene?.hasFall == true || (scene?.storm ?? 0) > 0
            FrameTimeline(fast: quick, paused: still || weatherPaused) { date in
                let frame = stage.frame(look: look, scene: scene, hold: hold,
                                                  at: date, still: still)
                sky(frame.look) {
                    if frame.scene != nil {
                        SkyWeatherLayer(frame: frame, date: date, still: still)
                            .ignoresSafeArea()
                    }
                }
            }
            .overlay {
                if !still, !weatherPaused, let stars = scene?.stars, stars > 0.35 {
                    ShootingStars(stars: stars).ignoresSafeArea()
                }
            }
            .task(id: SkyTarget(look: look, scene: scene)) {
                turning = true
                try? await Task.sleep(for: .seconds(SkyStage.flight + 0.4))
                if !Task.isCancelled { turning = false }
            }
        } else {
            sky(look) {
                // One moment of the weather, for a picture of the page.
                if let scene {
                    SkyWeatherLayer(frame: SkyStage.Frame(look: look, scene: scene),
                                    date: SkyWeatherLayer.epoch.addingTimeInterval(12), still: false)
                }
            }
                .animation(.easeInOut(duration: 1.1), value: look)
        }
    }

    /// The sky for this moment and weather, as numbers.
    private var look: SkyLook {
        let sun = self.sun
        let stops = SkyPalette.gradientHexes(sun: sun, kind: condition.kind)
        let e = sun.elevation
        return SkyLook(
            top: stops[0], mid: stops[1], bottom: stops[2],
            // The sun's glow, where the sun is: orange at the horizon, pale
            // gold overhead, fading out through twilight.
            glow: SkyPalette.ramp(e, [(-4, 0xFF8A5C), (2, 0xFF9E66), (10, 0xFFD9B0), (25, 0xFFF3D2)]),
            glowOpacity: 0.32 * glowDamp * SunEstimate.smooth(-9, -2, e),
            sunX: sun.point.x, sunY: sun.point.y,
            // The moon's, coming up as the sun's goes.
            moonOpacity: 0.13 * glowDamp * SunEstimate.smooth(-4, -12, e),
            // A soft mist that pools toward the horizon, tinted by the
            // horizon's own colour so it follows the sky through the day.
            haze: SkyPalette.mixHex(SkyPalette.clearStops(sun: sun)[2], 0xFFFFFF, 0.55),
            hazeStrength: 0.07 + 0.10 * sun.daylight)
    }

    private func sky<Weather: View>(_ look: SkyLook, @ViewBuilder weather: () -> Weather) -> some View {
        ZStack {
            LinearGradient(colors: [Color(hex: look.top), Color(hex: look.mid), Color(hex: look.bottom)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            // Soft sun/moon glow, gently diffused.
            RadialGradient(colors: [Color(hex: look.glow).opacity(look.glowOpacity), .clear],
                           center: UnitPoint(x: look.sunX, y: look.sunY),
                           startRadius: 0, endRadius: 560)
                .ignoresSafeArea()
                .blendMode(.screen)
            RadialGradient(colors: [Color(hex: 0xC4D4F2).opacity(look.moonOpacity), .clear],
                           center: SunEstimate.moonPoint, startRadius: 0, endRadius: 560)
                .ignoresSafeArea()
                .blendMode(.screen)

            // The weather itself, under the haze and scrim so it sits back in
            // the sky and type keeps its contrast over a bright cloud.
            weather()

            // Atmospheric haze drifting up from the horizon — a soft, misty
            // lightening that adds depth and a dreamy quality (on brand for Haze)
            // and keeps the lower sky from ever feeling heavy or hard-edged.
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.42),
                    .init(color: Color(hex: look.haze).opacity(look.hazeStrength * 0.5), location: 0.74),
                    .init(color: Color(hex: look.haze).opacity(look.hazeStrength), location: 1.0)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            // The sky always carries a deepening scrim so white type reads
            // comfortably (this is the app's default look); the Increase
            // Contrast setting strengthens it further. Bottom-weighted: the
            // haze lightens the sky exactly where the day palette is already
            // palest, and a flat scrim left the caption text down there under
            // 2:1 contrast in daylight. The extra depth eases in below the
            // fold, so the upper sky keeps its airiness.
            if !bare {
                LinearGradient(
                    stops: scrimStops(base: UIPrefs.shared.increaseContrast ? 0.38 : 0.22,
                                      bottom: UIPrefs.shared.increaseContrast ? 0.55 : 0.40),
                    startPoint: .top, endPoint: .bottom
                )
                .ignoresSafeArea()
            }
        }
    }

    private func scrimStops(base: Double, bottom: Double) -> [Gradient.Stop] {
        [
            .init(color: .black.opacity(base), location: 0),
            .init(color: .black.opacity(base), location: 0.45),
            .init(color: .black.opacity(base + (bottom - base) * 0.45), location: 0.72),
            .init(color: .black.opacity(bottom), location: 1),
        ]
    }

    // MARK: - Glow

    /// Dim the glow under heavy cloud/storm so it doesn't punch through.
    private var glowDamp: Double {
        switch condition.kind {
        case .overcast, .fog, .thunderstorm, .thunderstormHail: return 0.35
        case .drizzle, .rain, .showers, .freezingRain, .snow, .snowGrains, .snowShowers: return 0.55
        default: return 1
        }
    }
}
