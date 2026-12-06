//
//  SkyScene.swift
//  Weather
//
//  What the sky outside is doing, worked out from the current reading and
//  reduced to the handful of numbers the renderers need: how much cloud, of
//  what sort, and what colour the sun is turning it; which way the wind is
//  carrying it; where the sun or moon is; and what is falling and how hard.
//  The condition code says what kind of weather it is; the measurements
//  (cloud cover by layer, wind, precipitation, visibility, the sun's height)
//  say how much, and a seed from the place and the date shapes the cloud, so
//  no two partly cloudy skies are the same sky.
//

import SwiftUI

struct SkyScene: Equatable {
    // MARK: Cloud
    /// Share of the sky under the main (low and middle) deck, 0…1.
    var coverage: Double = 0
    /// Thin high cloud above it, 0…1.
    var cirrus: Double = 0
    /// How far down the screen the cloud reaches before it fades into the
    /// horizon, as a fraction of the height. Past 1 is wall to wall.
    var horizon: Double = 0.7
    var cloudOpacity: Double = 0.9
    /// Today's cloud, here: where in the noise it is cut from, how big its
    /// cells are, and how soft its edges.
    var seedX: Double = 0
    var seedY: Double = 0
    var cloudScale: Double = 1.55
    var softness: Double = 0.24
    /// Sunlit and shadowed cloud colours for this moment.
    var lit: UInt = 0xFFFFFF
    var shade: UInt = 0x8EA2BF

    // MARK: Light and stars
    /// The light the clouds are lit from: the sun by day, the moon by night.
    var lightX: Double = 0.8
    var lightY: Double = 0.16
    var stars: Double = 0

    // MARK: Weather
    /// Intensities, 0…1.
    var rain: Double = 0
    var snow: Double = 0
    var hail: Double = 0
    var storm: Double = 0
    var fog: Double = 0
    /// Cloud drift across the deck, in plane units per second (x east, y away).
    var driftX: Double = 0.01
    var driftY: Double = 0.003
    /// How far rain leans with the wind: points sideways per point fallen.
    var slant: Double = 0.04

    var hasFall: Bool { rain > 0 || snow > 0 || hail > 0 }
    /// Whether anything stands in front of the page: something falling, or
    /// fog thick enough to drift between the reader and the cards.
    var hasNear: Bool { hasFall || fog > 0.08 }

    /// Whether this is the same cloud as another scene's (the same place on
    /// the same day), so one can turn into the other instead of replacing it.
    func sharesCloud(with other: SkyScene) -> Bool {
        seedX == other.seedX && seedY == other.seedY
    }

    /// Part of the way from this sky to another: every amount and colour
    /// eased, the cloud itself (the seed) kept from whichever end is asked.
    func blended(to other: SkyScene, _ t: Double, keepingCloudOf keep: SkyScene) -> SkyScene {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        var s = SkyScene()
        s.coverage = mix(coverage, other.coverage)
        s.cirrus = mix(cirrus, other.cirrus)
        s.horizon = mix(horizon, other.horizon)
        s.cloudOpacity = mix(cloudOpacity, other.cloudOpacity)
        s.cloudScale = mix(cloudScale, other.cloudScale)
        s.softness = mix(softness, other.softness)
        s.lit = SkyPalette.mixHex(lit, other.lit, t)
        s.shade = SkyPalette.mixHex(shade, other.shade, t)
        s.lightX = mix(lightX, other.lightX)
        s.lightY = mix(lightY, other.lightY)
        s.stars = mix(stars, other.stars)
        s.rain = mix(rain, other.rain)
        s.snow = mix(snow, other.snow)
        s.hail = mix(hail, other.hail)
        s.storm = mix(storm, other.storm)
        s.fog = mix(fog, other.fog)
        s.driftX = mix(driftX, other.driftX)
        s.driftY = mix(driftY, other.driftY)
        s.slant = mix(slant, other.slant)
        s.seedX = keep.seedX
        s.seedY = keep.seedY
        return s
    }

    static func make(current: CurrentWeather,
                     hour: HourPoint?,
                     placeID: String,
                     speedUnit: SpeedUnit,
                     precipInInches: Bool,
                     now: Date, sunrise: Date?, sunset: Date?) -> SkyScene {
        let now = SkyDebug.now(now, sunrise: sunrise, sunset: sunset)
        var code = current.code
        var measured = true
        #if DEBUG
        // The same override SkyBackground honours; a forced sky has no
        // measurements behind it, so it falls back to the code's own defaults.
        // (Read as a number however it was written: a launch argument arrives as text.)
        if UserDefaults.standard.object(forKey: "debug_sky_code") != nil {
            let forced = UserDefaults.standard.integer(forKey: "debug_sky_code")
            code = forced
            measured = false
        }
        #endif
        let kind = WeatherCondition(code: code, isDay: current.isDay).kind
        let sun = SunEstimate(now: now, sunrise: sunrise, sunset: sunset, isDay: current.isDay)
        var scene = SkyScene()

        // MARK: Today's cloud. Seeded by the place and the date, so a city
        // keeps its sky all day and gets a new one tomorrow.
        // Not the condition: when the weather turns, the same cloud thickens or
        // thins rather than being swapped for another.
        var seedText = "\(placeID)|\(Int(now.timeIntervalSince1970 / 86_400))"
        #if DEBUG
        if let extra = UserDefaults.standard.string(forKey: "debug_sky_seed") { seedText += extra }
        #endif
        var rolls = Roll(seed: seedText)
        scene.seedX = rolls.next() * 240
        scene.seedY = rolls.next() * 240
        let size = rolls.next(), edge = rolls.next(), wisp = rolls.next()

        // MARK: Cloud — the measured cover, kept inside what the condition
        // allows so the sky never contradicts the word under the temperature.
        let range: ClosedRange<Double>
        switch kind {
        case .clear, .unknown:                  range = 0.00...0.10
        case .mainlyClear:                      range = 0.10...0.30
        case .partlyCloudy:                     range = 0.30...0.65
        case .overcast:                         range = 0.85...1.00
        case .fog:                              range = 0.60...1.00
        case .drizzle:                          range = 0.85...1.00
        case .rain, .freezingRain:              range = 0.93...1.00
        case .showers, .snowShowers:            range = 0.70...0.95
        case .snow, .snowGrains:                range = 0.90...1.00
        case .thunderstorm, .thunderstormHail:  range = 0.95...1.00
        }
        let span = range.upperBound - range.lowerBound
        let typical = range.lowerBound + span * (0.25 + 0.5 * size)
        let total = measured ? current.cloudCover / 100 : typical
        var deck = min(max(total, range.lowerBound), range.upperBound)
        var high = 0.0
        if measured, let hour, let low = hour.cloudCoverLow, let mid = hour.cloudCoverMid,
           let top = hour.cloudCoverHigh {
            // The layers say what sort of sky it is: when most of the cover
            // is high cloud, the sky is veiled rather than heaped.
            high = top / 100
            deck = min(deck, max(max(low, mid) / 100, range.lowerBound * (high > 0.3 ? 0.4 : 1)))
        } else if range.upperBound <= 0.65 {
            // No layer data: fair-weather skies get a little high cloud some days.
            high = wisp < 0.55 ? 0 : (wisp - 0.55) * 1.6
        }
        scene.coverage = deck
        scene.cirrus = min(1, high)
        scene.horizon = 0.60 + 0.60 * deck
        scene.cloudOpacity = 0.80 + 0.14 * deck
        // Broken cloud comes in every size and crispness; a solid deck is
        // always broad and soft.
        scene.cloudScale = 1.10 + 1.0 * size * (1 - 0.6 * deck)
        scene.softness = 0.13 + 0.16 * edge + 0.12 * deck

        // MARK: Fog and mist, from the visibility.
        let visibility = measured ? current.visibility : nil
        if kind == .fog {
            let thick = visibility.map { 1 - min(max($0 / 1500, 0), 1) } ?? 0.5
            scene.fog = 0.55 + 0.35 * thick
            scene.cloudOpacity = 0.55
        } else if let visibility, visibility < 6000 {
            scene.fog = 0.45 * (1 - visibility / 6000)
        }

        // MARK: What's falling. The code gives light / moderate / heavy; the
        // measured amount moves it within that.
        let amount = measured ? (precipInInches ? current.precipitation * 25.4 : current.precipitation) : 0
        func intensity(_ base: Double) -> Double {
            guard amount > 0 else { return base }
            let fromGauge = min(1, (amount * 3 / 10).squareRoot())
            return min(1, max(0.12, 0.6 * base + 0.4 * fromGauge))
        }
        switch code {
        case 51: scene.rain = intensity(0.16)
        case 53: scene.rain = intensity(0.28)
        case 55: scene.rain = intensity(0.40)
        case 56: scene.rain = intensity(0.25)
        case 57: scene.rain = intensity(0.42)
        case 61: scene.rain = intensity(0.38)
        case 63: scene.rain = intensity(0.62)
        case 65: scene.rain = intensity(0.92)
        case 66: scene.rain = intensity(0.42)
        case 67: scene.rain = intensity(0.80)
        case 80: scene.rain = intensity(0.48)
        case 81: scene.rain = intensity(0.72)
        case 82: scene.rain = intensity(1.00)
        case 71: scene.snow = intensity(0.32)
        case 73: scene.snow = intensity(0.60)
        case 75: scene.snow = intensity(0.95)
        case 77: scene.snow = intensity(0.28)
        case 85: scene.snow = intensity(0.60)
        case 86: scene.snow = intensity(0.95)
        case 95: scene.rain = intensity(0.85); scene.storm = 1
        case 96: scene.rain = intensity(0.85); scene.storm = 1; scene.hail = 0.45
        case 99: scene.rain = intensity(1.00); scene.storm = 1; scene.hail = 0.90
        default:
            switch kind {
            case .drizzle:                  scene.rain = intensity(0.28)
            case .rain, .freezingRain:      scene.rain = intensity(0.62)
            case .showers:                  scene.rain = intensity(0.72)
            case .snow, .snowShowers:       scene.snow = intensity(0.60)
            case .snowGrains:               scene.snow = intensity(0.28)
            case .thunderstorm:             scene.rain = intensity(0.85); scene.storm = 1
            case .thunderstormHail:         scene.rain = intensity(0.85); scene.storm = 1; scene.hail = 0.6
            default: break
            }
        }

        // MARK: Wind. The reading says where the wind comes from; cloud and
        // rain go the other way. Up the screen is north.
        let metresPerSecond: Double
        switch speedUnit {
        case .mph: metresPerSecond = current.windSpeed * 0.447
        case .kmh: metresPerSecond = current.windSpeed / 3.6
        case .ms:  metresPerSecond = current.windSpeed
        }
        let wind = measured ? min(max(metresPerSecond, 0), 22) : 2 + 6 * edge
        let from = (measured ? current.windDirection : 360 * wisp) * .pi / 180
        let east = -sin(from), north = -cos(from)
        let pace = 0.004 + 0.0022 * wind
        scene.driftX = east * pace
        scene.driftY = north * pace * 0.6
        scene.slant = min(max(east * wind * 0.022, -0.40), 0.40)

        // MARK: Light and stars. The sun and moon are a glow, never a disc;
        // the clouds are lit from wherever that glow is.
        let moonLight = (1 - cos(moonPhase(at: now) * 2 * .pi)) / 2      // 0 new … 1 full
        scene.stars = sun.darkness * (1 - scene.fog) * (1 - 0.9 * SunEstimate.smooth(0.6, 0.95, deck))
        let byMoon = sun.elevation < -4
        scene.lightX = byMoon ? SunEstimate.moonPoint.x : sun.point.x
        scene.lightY = byMoon ? SunEstimate.moonPoint.y : sun.point.y

        // MARK: Colour, from the sun's height: white over blue-grey at midday,
        // warming as it drops, an afterglow under the horizon, then moonlit
        // (brighter under a full moon than a new one).
        let e = sun.elevation
        let warmLit: UInt = sun.morning ? 0xFFD8BC : 0xFFC08E
        let warmShade: UInt = sun.morning ? 0x9A86AA : 0x66587E
        let moonLit = SkyPalette.mixHex(0x394567, 0x6C7DA8, moonLight)
        let sunlit = SkyPalette.ramp(e, [(-12, moonLit), (-6, 0xA87688), (-2, 0xF09A78), (2, warmLit),
                                          (9, 0xFFEEDB), (20, 0xFFFFFF)])
        let shadow = SkyPalette.ramp(e, [(-12, 0x121A36), (-6, 0x2A2C52), (-2, 0x4A416C), (2, warmShade),
                                          (9, 0x8593B2), (20, 0x8EA2BF)])
        // …pulled toward the weather's own mood, so a rain cloud is slate
        // rather than a fair-weather cloud with rain coming out of it.
        let (mood, strength) = SkyPalette.mood(kind)
        let moodNow = SkyPalette.mixHex(SkyPalette.mixHex(mood, 0x000000, 0.62), mood, sun.daylight)
        scene.lit = SkyPalette.mixHex(sunlit, SkyPalette.mixHex(moodNow, sunlit, 0.35), strength * 0.9)
        scene.shade = SkyPalette.mixHex(shadow, SkyPalette.mixHex(moodNow, 0x000000, 0.45), strength * 0.9)
        return scene
    }

    /// The moon's phase from the date alone: 0 new, 0.5 full.
    static func moonPhase(at date: Date) -> Double {
        let synodic = 29.530588853 * 86_400
        let knownNewMoon = 947_182_440.0        // 6 January 2000, 18:14 UTC
        let p = (date.timeIntervalSince1970 - knownNewMoon).truncatingRemainder(dividingBy: synodic) / synodic
        return p < 0 ? p + 1 : p
    }

    /// A few repeatable numbers in 0…1 from a string. Swift's own hashing is
    /// reseeded every launch, which would give a new sky each time the app
    /// opened.
    private struct Roll {
        private var state: UInt64
        init(seed: String) {
            var h: UInt64 = 0xcbf29ce484222325
            for byte in seed.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001b3 }
            state = h
        }
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
        }
    }
}
