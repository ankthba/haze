//
//  SunQuality.swift
//  Weather
//
//  Predicts how good a sunrise or sunset will look, from the forecast the app
//  already holds, with no extra network. The physics in brief: high and mid
//  clouds are the canvas the low sun paints from below; low clouds are a wall
//  between you and the horizon; haze mutes the palette; rain means no show.
//
//  Scores are 0–100 and deliberately opinionated: a clear sky earns a middling
//  score (pleasant, but nothing to catch fire), a broken deck of high cloud
//  over a clean horizon earns the top of the scale.
//

import Foundation

// MARK: - One rated event

nonisolated struct SunEvent: Identifiable {
    enum Kind: String {
        case sunrise = "Sunrise"
        case sunset = "Sunset"

        var symbolName: String {
            self == .sunrise ? "sunrise.fill" : "sunset.fill"
        }
    }

    var id: String { "\(kind.rawValue)-\(date.timeIntervalSince1970)" }
    let kind: Kind
    let date: Date
    /// nil when the forecast hours around the event carry no layered cloud
    /// data (a cached bundle from before the field existed, or the far end of
    /// the window).
    let rating: SunQuality.Rating?
}

// MARK: - The model

nonisolated enum SunQuality {

    struct Rating {
        /// 0–100.
        let score: Int
        /// The ingredients, each 0–100, for the breakdown UI.
        let canvas: Int      // high/mid cloud in the sweet spot
        let horizon: Int     // freedom from low cloud
        let clarity: Int     // visibility + dryness of the air
        let rainRisk: Int    // precipitation probability, as sampled
        /// Sampled inputs, kept for display.
        let cloudHigh: Double
        let cloudMid: Double
        let cloudLow: Double
        let humidity: Double
        /// Metres, when the model provides it.
        let visibility: Double?
        /// How much this is a storm clearing out in time for the sun, 0…1.
        var clearing: Double = 0

        var tier: Tier { Tier(score: score) }

        /// Two or three words naming the sky's defining feature, the reason
        /// behind the score, for list rows. Checked worst-news-first.
        func signature(_ voice: Voice = .editorial) -> String {
            let deck = min(cloudHigh + cloudMid * 0.5, 100)
            if clearing >= 0.5 { return voice.pick("clearing after rain", whimsy: "the storm's encore") }
            if rainRisk >= 50 { return voice.pick("rain likely", whimsy: "rain got there first") }
            if cloudLow >= 60 { return voice.pick("low cloud in the way", whimsy: "cloud in the front row") }
            if deck > 78 { return voice.pick("solid cloud", whimsy: "one very large cloud") }
            if clarity < 55 { return voice.pick("hazy", whimsy: "a bit smudged") }
            if deck < 12 { return voice.pick("clear sky", whimsy: "nothing to light up") }
            if canvas >= 80 { return voice.pick("good cloud for color", whimsy: "clouds in position") }
            return voice.pick("mixed cloud", whimsy: "could go either way")
        }
    }

    enum Tier: String {
        case poor = "Poor"
        case fair = "Fair"
        case good = "Good"
        case great = "Great"
        case spectacular = "Spectacular"

        init(score: Int) {
            switch score {
            case ..<25: self = .poor
            case ..<45: self = .fair
            case ..<65: self = .good
            case ..<85: self = .great
            default:    self = .spectacular
            }
        }

        /// One line of expectation-setting under the score.
        func blurb(_ voice: Voice = .editorial) -> String {
            switch self {
            case .poor:
                return voice.pick("Cloud or rain will probably hide it.",
                                  whimsy: "The sun is keeping this one to itself.")
            case .fair:
                return voice.pick("Soft light, not much color.",
                                  whimsy: "Pleasant, but don't run.")
            case .good:
                return voice.pick("Some color is likely near the horizon.",
                                  whimsy: "Worth a look out of the window.")
            case .great:
                return voice.pick("The cloud is well placed to catch real color.",
                                  whimsy: "Worth going outside for.")
            case .spectacular:
                return voice.pick("About as good as it gets. Go and look.",
                                  whimsy: "Drop everything and look up.")
            }
        }
    }

    /// The bar an event must clear before its alert fires. Stored by raw
    /// value; scores line up with the Tier boundaries.
    enum AlertGate: String, CaseIterable, Identifiable {
        case any, good, great

        var id: String { rawValue }

        var label: String {
            switch self {
            case .any:   return "Every day"
            case .good:  return "Good or better"
            case .great: return "Great or better"
            }
        }

        var minScore: Int {
            switch self {
            case .any:   return 0
            case .good:  return 45
            case .great: return 65
            }
        }
    }

    // MARK: Event list

    /// Every sunrise and sunset in the bundle's daily window, rated where the
    /// hourly forecast can support it, past events dropped. Chronological.
    static func upcomingEvents(in bundle: WeatherBundle, now: Date = Date()) -> [SunEvent] {
        var events: [SunEvent] = []
        for day in bundle.daily {
            if let sunrise = day.sunrise, sunrise > now {
                events.append(SunEvent(kind: .sunrise, date: sunrise,
                                       rating: rate(kind: .sunrise, at: sunrise, in: bundle)))
            }
            if let sunset = day.sunset, sunset > now {
                events.append(SunEvent(kind: .sunset, date: sunset,
                                       rating: rate(kind: .sunset, at: sunset, in: bundle)))
            }
        }
        return events.sorted { $0.date < $1.date }
    }

    // MARK: Scoring

    /// Rates one event from the hourly forecast around it.
    static func rate(kind: SunEvent.Kind, at date: Date, in bundle: WeatherBundle) -> Rating? {
        // The color show lives in the half-light: the hour before a sunrise
        // and the hour after a sunset matter as much as the moment itself.
        // Sample the surrounding hours, weighted toward the event.
        let window: TimeInterval = 90 * 60
        let nearby = bundle.hourly.filter { abs($0.date.timeIntervalSince(date)) <= window }
        guard !nearby.isEmpty else { return nil }

        func weighted(_ value: (HourPoint) -> Double?) -> Double? {
            var total = 0.0, weightSum = 0.0
            for hour in nearby {
                guard let v = value(hour) else { continue }
                let hoursAway = abs(hour.date.timeIntervalSince(date)) / 3600
                let w = 1 / (1 + hoursAway)
                total += v * w
                weightSum += w
            }
            return weightSum > 0 ? total / weightSum : nil
        }

        // Layered cloud is the heart of the model; without it there is no
        // honest rating.
        guard let high = weighted({ $0.cloudCoverHigh }),
              let mid = weighted({ $0.cloudCoverMid }),
              let low = weighted({ $0.cloudCoverLow })
        else { return nil }

        let humidity = weighted { $0.humidity } ?? 50
        let precipProb = weighted { $0.precipitationProbability } ?? 0
        let visibility = weighted { $0.visibility }

        // The canvas sets the ceiling; everything else can only take away.
        // Multiplying (rather than adding weighted terms) keeps a clear, dry,
        // rain-free evening from accumulating "free" points into a top score
        // when there is nothing overhead to light up.

        // Canvas: high cloud lights up best, mid cloud counts for half.
        //   The sweet spot is a broken deck (~30-60%); clear is pleasant but
        //   plain, and a solid sheet goes gray.
        //
        //   The descent used to fall 100 to 40 across deck 60-80, which put a
        //   cliff right where forecasts are noisiest: high and mid cloud move
        //   together between model runs, so a routine 15-point nudge in each
        //   crossed the whole cliff and the score collapsed. An 78% deck is
        //   still a good canvas in reality; only a closed lid kills it, and
        //   the low-cloud term below is what handles a blocked horizon.
        let deck = min(high + mid * 0.5, 100)
        let canvas = ramp(deck, points: [(0, 45), (15, 72), (30, 95), (55, 100),
                                         (75, 85), (90, 55), (100, 35)])

        // Horizon: low cloud stands between you and the light. A few
        //   fair-weather clouds are harmless; a closed deck ends the show.
        //   Eased for the same reason as the canvas: scattered low cloud
        //   should cost a little, not half the score.
        let horizon = ramp(low, points: [(0, 100), (20, 97), (45, 72), (70, 38), (100, 12)])

        // Clarity: how clean the light's path is. Visibility where the model
        //   provides it, humidity as the haze proxy otherwise; heavy humidity
        //   mutes the palette either way.
        var clarity: Double
        if let visibility {
            clarity = ramp(visibility, points: [(2_000, 40), (10_000, 70),
                                                (25_000, 92), (40_000, 100)])
        } else {
            clarity = ramp(humidity, points: [(30, 100), (60, 88), (85, 62), (100, 45)])
        }
        // Heavy humidity mutes the palette even when horizontal visibility
        // reads fine. Blend the cap in rather than stepping to it: as a hard
        // `if humidity > 85 { min(clarity, 62) }` this knocked thirty points
        // off the instant the forecast crossed 85%, and a muggy evening
        // hovering either side of that line flickered between tiers.
        clarity = min(clarity, ramp(humidity, points: [(80, 100), (90, 62), (100, 50)]))

        // Rain: a steepening drag, then a hard veto below.
        let rain = 100 - precipProb * 0.7

        var score = canvas * (horizon / 100) * (clarity / 100) * (rain / 100)

        // Vetoes: an overcast low deck or probable rain caps the night no
        // matter how promising the layers above look.
        if low >= 80 { score = min(score, 18) }
        if precipProb >= 80 { score = min(score, 25) }

        let storm = clearingStorm(at: date, in: bundle)
        if storm.score > score { score += (storm.score - score) * storm.clearing }

        return Rating(score: Int(score.rounded()),
                      canvas: Int(canvas.rounded()),
                      horizon: Int(horizon.rounded()),
                      clarity: Int(clarity.rounded()),
                      rainRisk: Int(precipProb.rounded()),
                      cloudHigh: high, cloudMid: mid, cloudLow: low,
                      humidity: humidity, visibility: visibility,
                      clearing: storm.clearing)
    }

    /// The dramatic ones. Rain through the afternoon that is gone by sunset
    /// leaves broken cloud overhead, a gap low down where the light gets in,
    /// and air it has just washed. The averages above can't see that: they
    /// smear the storm over the evening that follows, and mark it down for
    /// rain that has stopped, for damp that isn't haze, and for the heavy
    /// cloud that is about to light up. So this looks at the sky before the
    /// event and the sky at it separately. It fades in with each condition, so
    /// a wobble in the forecast moves the score rather than flipping it.
    private static func clearingStorm(at date: Date, in bundle: WeatherBundle)
        -> (clearing: Double, score: Double) {
        func hours(_ range: ClosedRange<Double>) -> [HourPoint] {
            bundle.hourly.filter { range.contains($0.date.timeIntervalSince(date) / 60) }
        }
        let before = hours(-300 ... -60), during = hours(-50 ... 70)
        guard let wettest = before.map(\.precipitationProbability).max(), !during.isEmpty else { return (0, 0) }
        func average(_ value: (HourPoint) -> Double?) -> Double? {
            let values = during.compactMap(value)
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
        guard let high = average({ $0.cloudCoverHigh }), let mid = average({ $0.cloudCoverMid }),
              let low = average({ $0.cloudCoverLow }) else { return (0, 0) }
        let rain = average { $0.precipitationProbability } ?? 0
        let deck = min(high + mid * 0.5, 100)

        let rained = ramp(wettest, points: [(35, 0), (65, 1)])
        let stopped = ramp(rain, points: [(20, 1), (50, 0)])
        let gap = ramp(low, points: [(35, 1), (75, 0)])
        let overhead = ramp(deck, points: [(15, 0), (40, 1)])
        // Mist rising off wet ground hides everything, however clean it is.
        let clear = average { $0.visibility }.map { ramp($0, points: [(3_000, 0), (9_000, 1)]) } ?? 1
        let clearing = rained * stopped * gap * overhead * clear

        // Even a solid sheet will do here: it is the storm's back edge, lit
        // from below through the gap behind it.
        let canvas = ramp(deck, points: [(15, 72), (40, 100), (75, 100), (100, 86)])
        let horizon = ramp(low, points: [(0, 100), (30, 97), (55, 78), (75, 45)])
        return (clearing, canvas * horizon / 100 * (100 - rain * 0.4) / 100)
    }

    // MARK: - Narrative

    /// Two or three warm sentences about the event, the same editorial voice
    /// as the home screen's daily brief. Verdict first, then timing advice,
    /// then a garnish about the air; each sentence earns its place or is
    /// dropped. Whimsy mode swaps the wording, not the structure. On the main
    /// actor because the event time follows the user's 12/24-hour setting.
    @MainActor
    static func narrative(kind: SunEvent.Kind,
                          rating: Rating,
                          eventDate: Date,
                          timezone: TimeZone,
                          voice: Voice = .editorial) -> String {
        let deck = min(rating.cloudHigh + rating.cloudMid * 0.5, 100)
        let time = Fmt.time(eventDate, timezone: timezone)
        let sunset = kind == .sunset

        let verdict: String
        if rating.clearing >= 0.5, rating.score >= 45 {
            verdict = voice.pick(
                "Rain clears out ahead of \(sunset ? "sunset" : "sunrise"), leaving broken cloud and clean air. That's how the dramatic ones happen.",
                whimsy: "The storm is leaving just in time, and it does like to make an exit.")
        } else {
            switch rating.tier {
            case .spectacular:
                verdict = voice.pick(
                    "High, broken cloud over a clear horizon is about as good as a \(sunset ? "sunset" : "sunrise") gets.",
                    whimsy: sunset ? "Cancel something, because this one is showing off."
                                   : "Set the alarm and don't argue with it, because this one is showing off.")
            case .great:
                verdict = voice.pick("There's enough cloud to catch the light, and a gap for the sun to reach it.",
                                     whimsy: "The clouds have good seats and the sun has a clear run at them.")
            case .good:
                verdict = deck < 15
                    ? voice.pick("A clear sky, so a simple amber glow without much color above it.",
                                 whimsy: "No clouds to paint on, so the sun is working in plain amber.")
                    : voice.pick("Some color is likely where the light catches the higher cloud.",
                                 whimsy: sunset ? "Some pink is likely, though nothing you'd skip dinner for."
                                                : "Some pink is likely, though nothing you'd wake the neighbors for.")
            case .fair:
                verdict = rating.cloudLow >= 45
                    ? voice.pick("Low cloud on the horizon will hide most of it.",
                                 whimsy: "Low cloud has parked right in front of the good part.")
                    : voice.pick("A muted one, with little up there for the light to catch.",
                                 whimsy: sunset ? "It gets dark, and that's about the whole show."
                                                : "It gets light, and that's about the whole show.")
            case .poor:
                if rating.rainRisk >= 50 {
                    verdict = sunset
                        ? voice.pick("Rain is likely around sunset, so don't expect to see it.",
                                     whimsy: "Rain is likely around sunset, so the sun is leaving by the back door.")
                        : voice.pick("Rain is likely around sunrise, so don't expect to see it.",
                                     whimsy: "Rain is likely around sunrise, so the sun is coming in by the back door.")
                } else {
                    verdict = voice.pick("Thick cloud, so the sun will \(sunset ? "set" : "rise") out of sight.",
                                         whimsy: "It's happening behind a very large cloud, so you'll have to take our word for it.")
                }
            }
        }

        var timing: String?
        switch rating.tier {
        case .great, .spectacular:
            timing = sunset
                ? voice.pick("The color usually peaks ten to twenty minutes after the sun goes down.",
                             whimsy: "Stay ten to twenty minutes past \(time), because the encore beats the show.")
                : voice.pick("The color peaks in the minutes before the sun comes up.",
                             whimsy: "Be out there before \(time), since the best of it doesn't wait.")
        case .good:
            timing = sunset
                ? voice.pick("Golden hour starts about an hour before \(time).",
                             whimsy: "Golden hour starts about an hour before \(time), when everyone looks good.")
                : voice.pick("The sky starts to warm well before \(time).",
                             whimsy: "The sky warms up well before \(time), unlike most of us.")
        case .fair, .poor:
            timing = nil
        }

        var garnish: String?
        if rating.tier != .poor {
            if rating.clearing >= 0.5 {
                // The verdict has already said the air is clean.
            } else if rating.clarity >= 88 {
                garnish = voice.pick("The air is clear, so any color will be sharp.",
                                     whimsy: "The air is clear, so any color comes at full strength.")
            } else if rating.clarity < 60 {
                garnish = voice.pick("Haze will soften it.", whimsy: "Haze will smudge it a little, in a nice way.")
            }
        }

        return [verdict, timing, garnish].compactMap { $0 }.joined(separator: " ")
            .replacingOccurrences(of: "'", with: "\u{2019}")
    }

    /// Piecewise-linear interpolation through (input, output) points, clamped
    /// at both ends. Points must be sorted by input.
    private static func ramp(_ x: Double, points: [(Double, Double)]) -> Double {
        guard let first = points.first, let last = points.last else { return 0 }
        if x <= first.0 { return first.1 }
        if x >= last.0 { return last.1 }
        for i in 1..<points.count where x <= points[i].0 {
            let (x0, y0) = points[i - 1]
            let (x1, y1) = points[i]
            let t = (x - x0) / (x1 - x0)
            return y0 + t * (y1 - y0)
        }
        return last.1
    }
}
