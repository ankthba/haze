//
//  Insights.swift
//  Weather
//
//  Composed, human sentences derived from the forecast: the nowcast line
//  ("Rain starting around 3:40") and the daily brief, the app's editorial
//  voice doing actual work. Pure functions over the bundle; no networking,
//  no AI, just careful templating.
//
//  Every sentence is written in both registers (see `Voice`). Which facts
//  appear, in what order, and under what thresholds is identical either way;
//  only the wording moves.
//

import Foundation

// MARK: - Rain nowcast (15-minute resolution)

struct RainNowcast {
    enum Phase {
        case starting(Date)              // dry now, rain begins
        case startingAndEnding(Date, Date)
        case easing(Date)                // wet now, rain ends
        case persisting                  // wet now, wet through the window
    }
    let phase: Phase

    /// The under-hero sentence. Uses the location's clock. `snow` when what
    /// is falling, or about to, is snow: the nowcast only knows an amount.
    func sentence(timezone: TimeZone, voice: Voice = .editorial, snow: Bool = false) -> String {
        let what = snow ? "Snow" : "Rain"
        switch phase {
        case .starting(let start):
            let at = Fmt.time(start, timezone: timezone)
            return voice.pick("\(what) starting around \(at)",
                              whimsy: "\(what) has plans for around \(at)")
        case .startingAndEnding(let start, let end):
            let from = Fmt.time(start, timezone: timezone)
            let to = Fmt.time(end, timezone: timezone)
            return voice.pick("\(what) from about \(from) to \(to)",
                              whimsy: "\(what) is visiting, about \(from) to \(to)")
        case .easing(let end):
            let at = Fmt.time(end, timezone: timezone)
            return voice.pick("\(what) easing around \(at)",
                              whimsy: "\(what) gives up around \(at)")
        case .persisting:
            return voice.pick("\(what) continuing for the next few hours",
                              whimsy: "\(what) is here for a few hours")
        }
    }

    /// `wetThreshold` is in the bundle's own precipitation unit: a trace in
    /// millimetres is a different number than a trace in inches, so the caller
    /// (who knows the unit) supplies it.
    static func compute(minutely: [MinutePoint]?,
                        now: Date = Date(),
                        wetThreshold: Double) -> RainNowcast? {
        guard let minutely, !minutely.isEmpty else { return nil }
        // Steps cover [date, date+15min): MinutePoint dates a step by its
        // start, the parse having moved Open-Meteo's end-of-step stamp back
        // (its amounts are the sum over the preceding fifteen minutes, and
        // read as starts they announced rain a quarter hour late). Keep the
        // step in progress and everything after it.
        let steps = minutely.filter { $0.date.addingTimeInterval(MinutePoint.step) > now }
        guard steps.count >= 2 else { return nil }

        let wet = steps.map { $0.precipitation >= wetThreshold }
        let firstWet = wet.firstIndex(of: true)

        if wet[0] {
            // Raining now: find where it stops (and stays stopped).
            if let end = lastingTransition(in: wet, to: false) {
                return RainNowcast(phase: .easing(steps[end].date))
            }
            return RainNowcast(phase: .persisting)
        }
        guard let start = firstWet else { return nil }   // dry throughout
        let startDate = steps[start].date
        // Does it also end inside the window?
        let after = Array(wet[start...])
        if let endOffset = lastingTransition(in: after, to: false), start + endOffset < steps.count {
            return RainNowcast(phase: .startingAndEnding(startDate, steps[start + endOffset].date))
        }
        return RainNowcast(phase: .starting(startDate))
    }

    /// Index of the first flip to `target` that then *holds* for the rest of
    /// the window (a single dry step inside a shower isn't "easing").
    private static func lastingTransition(in states: [Bool], to target: Bool) -> Int? {
        for i in states.indices.dropFirst() where states[i] == target {
            if states[i...].allSatisfy({ $0 == target }) { return i }
        }
        return nil
    }
}

// MARK: - Daily brief

/// Up to three sentences about the day ahead, the way a friend who had looked
/// would tell you: what it's doing, when that changes, and what to do about
/// it. Plain words and a clock time beat a pretty phrase. Whimsy mode tells
/// the same facts with a straighter face and a worse joke, never more of them.
enum DailyBrief {
    /// A few ways to say each thing, one chosen by the day and the place: the
    /// same words every morning stop being read.
    private struct Turn {
        let seed: Int

        init(place: Place, now: Date, timezone: TimeZone) {
            let day = Int((now.timeIntervalSince1970 + Double(timezone.secondsFromGMT(for: now))) / 86_400)
            seed = place.name.unicodeScalars.reduce(day) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFFF }
        }

        func callAsFunction(_ options: String...) -> String { options[seed % options.count] }
    }

    /// `usesFahrenheit` picks the dew-point comfort threshold and, with the
    /// precipitation setting, the snow-unit label; the bundle's numbers
    /// arrive in the user's own units.
    static func compose(bundle: WeatherBundle,
                        nowcast: RainNowcast?,
                        usesFahrenheit: Bool = true,
                        voice: Voice = .editorial,
                        now: Date = Date()) -> String {
        let tz = bundle.timezone
        let turn = Turn(place: bundle.place, now: now, timezone: tz)

        // Candidates in priority order; the brief takes the first three that
        // apply. Restraint is the design: a standfirst, not a bulletin.
        let candidates: [String?] = [
            skySentence(bundle: bundle, nowcast: nowcast, now: now, timezone: tz, voice: voice, turn: turn),
            snowSentence(bundle: bundle, usesFahrenheit: usesFahrenheit, voice: voice),
            uvSentence(bundle: bundle, now: now, timezone: tz, voice: voice),
            windSentence(bundle: bundle, now: now, voice: voice, turn: turn),
            muggySentence(bundle: bundle, usesFahrenheit: usesFahrenheit, now: now, voice: voice),
            yesterdaySentence(bundle: bundle, now: now, voice: voice, turn: turn),
            weekendSentence(bundle: bundle, now: now, timezone: tz, voice: voice),
        ]
        return candidates.compactMap { $0 }.prefix(3).joined(separator: " ")
            .replacingOccurrences(of: "'", with: "\u{2019}")
    }

    // MARK: What it's doing, and when that changes

    /// What's coming down, as a reader would name it.
    private static func fall(_ condition: WeatherCondition) -> String {
        switch condition.kind {
        case .drizzle: "Drizzle"
        case .freezingRain: "Freezing rain"
        case .snow, .snowGrains, .snowShowers: "Snow"
        case .thunderstorm, .thunderstormHail: "Thunderstorms"
        default: "Rain"
        }
    }

    private static func skySentence(bundle: WeatherBundle, nowcast: RainNowcast?, now: Date,
                                    timezone: TimeZone, voice: Voice, turn: Turn) -> String? {
        let reading = bundle.currentReading(at: now)
        let condition = reading.condition
        // The rest of today, and in the evening the night that follows it.
        let ahead = bundle.hourly.filter {
            $0.date > now && (isSameDay($0.date, as: now, timezone: timezone)
                              || $0.date < now.addingTimeInterval(9 * 3600))
        }
        let rest = condition.isDay ? "day" : "night"
        func hour(_ point: HourPoint) -> String { Fmt.hour(point.date, timezone: timezone) }

        // Imminent rain outranks the hourly outlook.
        if let nowcast {
            let snowy = condition.isSnowy
            let what = condition.isWet ? fall(condition) : "Rain"
            switch nowcast.phase {
            case .starting(let start):
                let at = Fmt.time(start, timezone: timezone)
                return voice.pick("Dry for now, with rain starting around \(at).",
                                  whimsy: turn("Dry for now, but the rain has an appointment around \(at).",
                                               "You have until around \(at) before the rain finds you."))
            case .startingAndEnding(let start, let end):
                let from = Fmt.time(start, timezone: timezone), to = Fmt.time(end, timezone: timezone)
                return voice.pick("Rain from about \(from) to \(to), and dry either side of it.",
                                  whimsy: "The rain has booked \(from) to \(to), so run your errands around it.")
            case .easing(let end):
                let at = Fmt.time(end, timezone: timezone)
                return voice.pick("\(what) until around \(at), then a drier spell.",
                                  whimsy: snowy ? "The snow calls it a day around \(at)."
                                                : "Hold on until around \(at), when the rain loses interest.")
            case .persisting:
                return voice.pick("\(what) for the next few hours at least.",
                                  whimsy: snowy ? "The snow is staying a few hours, so put the kettle on."
                                                : "The rain has unpacked its bags and is staying a few hours.")
            }
        }

        // Already coming down: say when it stops.
        if condition.isWet {
            let what = fall(condition)
            if let dry = ahead.first(where: { $0.precipitationProbability < 30 }) {
                let by = hour(dry)
                let holds = !ahead.contains { $0.date > dry.date && $0.precipitationProbability >= 55 }
                return voice.pick("\(what) until about \(by), then \(holds ? "dry" : "a break before more").",
                                  whimsy: {
                    switch condition.kind {
                    case .freezingRain: return "Freezing rain until about \(by), so walk like a penguin."
                    case .snow, .snowGrains, .snowShowers:
                        return "Snow until about \(by), which is time enough for a decent snowman."
                    case .thunderstorm, .thunderstormHail:
                        return "Thunder until about \(by), best enjoyed from the sofa."
                    default:
                        return turn("Umbrella weather until about \(by).",
                                    "The rain packs up around \(by), and not a minute before.")
                    }
                }())
            }
            return voice.pick("\(what) for the rest of the \(rest).", whimsy: {
                switch condition.kind {
                case .freezingRain: return "Freezing rain for the rest of the \(rest), so stay in if you can."
                case .snow, .snowGrains, .snowShowers:
                    return "Snow for the rest of the \(rest), and it isn't even trying to be subtle."
                case .thunderstorm, .thunderstormHail:
                    return "Thunder for the rest of the \(rest), so expect the dog on your lap."
                default:
                    return condition.isDay
                        ? turn("Rain for the rest of the day, so find the good socks.",
                               "Rain for the rest of the day, and the plants are thrilled.")
                        : "Rain all night, which is excellent for sleeping."
                }
            }())
        }

        // Dry now, wet later: how long there is, and how long it lasts.
        if let start = ahead.firstIndex(where: { $0.precipitationProbability >= 55 }) {
            let first = ahead[start]
            let what = first.condition.isWet ? fall(first.condition).lowercased() : "rain"
            let from = hour(first)
            if let end = ahead[start...].first(where: { $0.precipitationProbability < 30 }) {
                return voice.pick("Dry until about \(from), then \(what) until \(hour(end)).",
                                  whimsy: "You have until about \(from) before the \(what), and it clears off around \(hour(end)).")
            }
            return voice.pick("Dry until about \(from), then \(what) into the night.",
                              whimsy: turn("Get it done before \(from), because after that it's \(what).",
                                           "Dry until about \(from), and then the \(what) moves in for the night."))
        }
        if let peak = ahead.max(by: { $0.precipitationProbability < $1.precipitationProbability }),
           peak.precipitationProbability >= 35 {
            let odds = Fmt.percent(peak.precipitationProbability)
            return voice.pick("Mostly dry, with a \(odds) chance of rain around \(hour(peak)).",
                              whimsy: "Probably dry, though there's a \(odds) chance around \(hour(peak)) that it isn't.")
        }

        // Dry throughout. The sky changing is news; otherwise the temperature is.
        let isCovered = condition.kind == .overcast || condition.kind == .fog
        func holdsFrom(_ test: (HourPoint) -> Bool) -> HourPoint? {
            guard let i = ahead.indices.first(where: { i in
                i + 2 < ahead.count && ahead[i...(i + 2)].allSatisfy(test)
            }) else { return nil }
            return ahead[i]
        }
        if condition.isDay {
            if isCovered, let sun = holdsFrom({ $0.isDay && $0.code <= 1 }) {
                let was = condition.kind == .fog ? "Foggy" : "Cloudy"
                return voice.pick("\(was) until about \(hour(sun)), then sunny.",
                                  whimsy: "The sun is running late and gets here around \(hour(sun)).")
            }
            if !isCovered, let cloud = holdsFrom({ $0.isDay && $0.code == 3 }) {
                return voice.pick("\(plain(condition)) until about \(hour(cloud)), then clouding over.",
                                  whimsy: "Enjoy the sun until about \(hour(cloud)), when the clouds want a turn.")
            }
        }

        let opening = voice.pick(plain(condition), whimsy: playful(condition, turn: turn))
        // Mention the high only while the peak is genuinely still ahead. The
        // warmest *remaining* hour must actually reach it, or an evening brief
        // claims 84° is coming at 10 PM.
        let todays = ahead.filter { isSameDay($0.date, as: now, timezone: timezone) }
        if let today = bundle.today(at: now),
           reading.temperature < today.tempMax - 2,
           let peak = todays.max(by: { $0.temperature < $1.temperature }),
           peak.temperature >= today.tempMax - 1 {
            let high = Fmt.tempDegree(today.tempMax)
            return voice.pick("\(opening), reaching \(high) by \(hour(peak)).",
                              whimsy: "\(opening), with \(high) on the way by \(hour(peak)).")
        }
        // After dark, how cold it gets by morning.
        if !condition.isDay, let coldest = ahead.min(by: { $0.temperature < $1.temperature }),
           coldest.temperature <= reading.temperature - 2 {
            let low = Fmt.tempDegree(coldest.temperature)
            return voice.pick("\(opening) tonight, down to \(low) by \(hour(coldest)).",
                              whimsy: "\(opening), and it's down to \(low) by \(hour(coldest)).")
        }
        return voice.pick(condition.isDay ? "\(opening), and dry for the rest of the day."
                                          : "\(opening), and dry through the night.",
                          whimsy: "\(opening), and nothing else on the schedule.")
    }

    private static func plain(_ condition: WeatherCondition) -> String {
        switch condition.kind {
        case .clear: condition.isDay ? "Sunny" : "Clear"
        case .mainlyClear: condition.isDay ? "Mostly sunny" : "Mostly clear"
        case .partlyCloudy: condition.isDay ? "Sun and cloud" : "Partly cloudy"
        case .overcast: "Cloudy"
        case .fog: "Foggy"
        default: "Quiet"
        }
    }

    private static func playful(_ condition: WeatherCondition, turn: Turn) -> String {
        switch condition.kind {
        case .clear:
            condition.isDay
                ? turn("Not a cloud to be found", "The sky has nothing to hide", "Suspiciously perfect out there")
                : turn("Every star turned up tonight", "A very clear night, so look up")
        case .mainlyClear:
            condition.isDay
                ? turn("Blue sky, plus one token cloud", "Sun, with a cloud for scale")
                : turn("Mostly stars tonight", "A clear night with a cloud or two out late")
        case .partlyCloudy:
            condition.isDay
                ? turn("The sun and the clouds are taking turns", "Half sun, half cloud, no hard feelings")
                : turn("The moon is playing peekaboo", "The clouds are working the night shift")
        case .overcast:
            condition.isDay
                ? turn("One enormous cloud, wall to wall", "Gray, in every direction you check", "The sun called in sick")
                : "The stars are all there, just behind a cloud"
        case .fog:
            turn("Fog, so the view is mostly a rumor", "Somebody has misplaced the horizon")
        default:
            "The sky isn't saying much"
        }
    }

    // MARK: What to do about it

    private static func snowSentence(bundle: WeatherBundle, usesFahrenheit: Bool,
                                     voice: Voice) -> String? {
        guard let snow = bundle.today?.snowfallSum, snow > 0.2 else { return nil }
        // Labelled from the precipitation setting, which is the unit
        // Open-Meteo sent the total in (see Fmt.snowfall).
        let amount = Fmt.snowfall(snow, unit: usesFahrenheit ? .fahrenheit : .celsius)
        return voice.pick("About \(amount) of snow by tonight.",
                          whimsy: "About \(amount) of snow by tonight, so decide now who's shoveling.")
    }

    private static func uvSentence(bundle: WeatherBundle, now: Date, timezone: TimeZone,
                                   voice: Voice) -> String? {
        let strong = bundle.hourly.filter {
            isSameDay($0.date, as: now, timezone: timezone) && $0.uvIndex >= 8
        }
        guard let first = strong.first, let last = strong.last,
              last.date > now else { return nil }
        let from = Fmt.hour(first.date, timezone: timezone)
        let to = Fmt.hour(last.date, timezone: timezone)
        // One qualifying hour is a moment, not a window: "from 1 PM to 1 PM"
        // is what a range with identical ends reads like, and it shipped.
        let when = first.date == last.date ? "around \(from)" : "from \(from) to \(to)"
        return voice.pick("UV is very high \(when), so wear sunscreen.",
                          whimsy: "The sun is not messing about \(when), so it's hat, shade and sunscreen.")
    }

    private static func muggySentence(bundle: WeatherBundle, usesFahrenheit: Bool,
                                      now: Date, voice: Voice) -> String? {
        guard let dew = bundle.currentReading(at: now).dewPoint else { return nil }
        let threshold: Double = usesFahrenheit ? 67 : 19.5
        guard dew >= threshold else { return nil }
        return voice.pick("Muggy, with a dew point near \(Fmt.tempDegree(dew)).",
                          whimsy: "With a dew point near \(Fmt.tempDegree(dew)), the air is basically soup.")
    }

    private static func windSentence(bundle: WeatherBundle, now: Date, voice: Voice, turn: Turn) -> String? {
        // Only when wind is actually a character in today's story.
        let reading = bundle.currentReading(at: now)
        let gust = reading.windGust, speed = reading.windSpeed
        guard let today = bundle.today else { return nil }
        if gust >= max(2 * speed, 25), gust >= 25 {
            let from = compassPhrase(reading.windDirection)
            return voice.pick("Gusts to \(Fmt.speed(gust)) from the \(from).",
                              whimsy: "Gusts to \(Fmt.speed(gust)) from the \(from), "
                                + turn("so say goodbye to your umbrella.", "so bring in the lawn chairs."))
        }
        if today.windSpeedMax >= 20, speed < today.windSpeedMax * 0.6 {
            let from = compassPhrase(today.windDirectionDominant)
            return voice.pick("Windier later, from the \(from).",
                              whimsy: "The wind picks up from the \(from) later, so don't bother with your hair.")
        }
        return nil
    }

    private static func yesterdaySentence(bundle: WeatherBundle, now: Date, voice: Voice, turn: Turn) -> String? {
        guard let yesterday = bundle.yesterday else { return nil }
        // Prefer the like-for-like hour; fall back to highs.
        let delta: Int, than: String
        if let then = yesterday.sameHourTemperature {
            delta = Int((bundle.currentReading(at: now).temperature - then).rounded())
            than = "this time yesterday"
            guard abs(delta) >= 2 else {
                return voice.pick("About the same as this time yesterday.",
                                  whimsy: turn("It's yesterday again, so wear that.",
                                               "Yesterday's weather, reheated."))
            }
        } else {
            delta = Int(((bundle.today?.tempMax ?? bundle.currentReading(at: now).temperature)
                         - yesterday.high).rounded())
            than = "yesterday's high"
            guard abs(delta) >= 3 else { return nil }
        }
        let gap = "\(degreeWord(abs(delta))) \(delta > 0 ? "warmer" : "cooler") than \(than)"
        return voice.pick("\(gap).",
                          whimsy: abs(delta) < 5 ? "\(gap), if anyone asks."
                              : "\(gap), so yesterday's outfit won't do.")
    }

    /// Thursday's and Friday's look ahead.
    private static func weekendSentence(bundle: WeatherBundle, now: Date, timezone: TimeZone,
                                        voice: Voice) -> String? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timezone
        let weekday = cal.component(.weekday, from: now)
        guard weekday == 5 || weekday == 6 else { return nil }   // Thu or Fri

        let weekend = bundle.daily.filter {
            let d = cal.component(.weekday, from: $0.date)
            return (d == 7 || d == 1) && $0.date > now            // Sat/Sun ahead
        }
        guard weekend.count >= 2 else { return nil }
        let saturday = weekend[0], sunday = weekend[1]
        let rainGap = saturday.precipitationProbabilityMax - sunday.precipitationProbabilityMax
        if abs(rainGap) >= 25 {
            let (nicer, wetter) = rainGap < 0 ? (saturday, sunday) : (sunday, saturday)
            let good = Fmt.fullWeekday(nicer.date, timezone: timezone)
            let bad = Fmt.fullWeekday(wetter.date, timezone: timezone)
            let odds = Fmt.percent(wetter.precipitationProbabilityMax)
            return voice.pick("\(good) is the better day this weekend, with a \(odds) chance of rain on \(bad).",
                              whimsy: "Make your weekend plans for \(good), because \(bad) has a \(odds) chance of rain.")
        }
        if max(saturday.precipitationProbabilityMax, sunday.precipitationProbabilityMax) < 30 {
            return voice.pick("The weekend looks dry.",
                              whimsy: "The weekend looks dry, so you're out of excuses.")
        }
        return nil
    }

    /// "Today" is the day holding `now` on the place's calendar, never the
    /// wall clock's: the brief is composed for the moment the caller names.
    /// Asking `Fmt.isToday` here made a brief composed for any other moment
    /// (the tests' fixed noon, once that date had passed) find none of its
    /// day's hours, and the UV window and the rain timing silently dropped
    /// out of it.
    private static func isSameDay(_ date: Date, as now: Date, timezone: TimeZone) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timezone
        return cal.isDate(date, inSameDayAs: now)
    }

    /// "Four degrees", "Eleven degrees", "15 degrees": words while they read
    /// gracefully, numerals once they stop.
    private static func degreeWord(_ n: Int) -> String {
        let words = [1: "One", 2: "Two", 3: "Three", 4: "Four", 5: "Five",
                     6: "Six", 7: "Seven", 8: "Eight", 9: "Nine", 10: "Ten",
                     11: "Eleven", 12: "Twelve"]
        let lead = words[n] ?? String(n)
        return "\(lead) degree\(n == 1 ? "" : "s")"
    }

    private static func compassPhrase(_ degrees: Double) -> String {
        switch Fmt.windDirectionLabel(degrees) {
        case "N", "NNE", "NNW": "north"
        case "NE", "ENE": "northeast"
        case "E", "ESE": "east"
        case "SE", "SSE": "southeast"
        case "S", "SSW": "south"
        case "SW", "WSW": "southwest"
        case "W", "WNW": "west"
        default: "northwest"
        }
    }
}
