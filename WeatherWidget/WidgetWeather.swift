//
//  WidgetWeather.swift
//  WeatherWidget
//
//  Lets the widget fetch its own forecast so it refreshes on WidgetKit's schedule
//  even when the app isn't opened. Self-contained (a small Open-Meteo request +
//  the WMO/sky mappings) to keep the extension independent of the app target.
//
//  The request is the app's Classic one cut down to what a widget draws: the
//  same best-match current reading, the same NBM temperatures spliced over the
//  hours and the days wherever the app's own overlay would splice them, and
//  the same rounding. One call for the place, plus the NBM call where it
//  applies; never more, because Open-Meteo's rate limit has taken the whole
//  app down before.
//

import Foundation
import WidgetKit

// MARK: - Location shared from the app (matches the app's copy in WidgetSharing)

nonisolated struct WidgetLocation: Codable {
    let latitude: Double
    let longitude: Double
    let name: String
    let timezone: String
    let temperatureUnit: String   // "celsius" | "fahrenheit"
    let windSpeedUnit: String
    let precipitationUnit: String
    var countryCode: String? = nil

    /// The same place in the units (and clock) the app is set to now.
    func applying(_ prefs: WidgetUnitPrefs) -> WidgetLocation {
        WidgetLocation(latitude: latitude, longitude: longitude, name: name, timezone: timezone,
                       temperatureUnit: prefs.temperatureUnit, windSpeedUnit: prefs.windSpeedUnit,
                       precipitationUnit: prefs.precipitationUnit, countryCode: countryCode)
    }

    /// The pinned widget's id for this place, `Place.id`'s formula.
    var placeID: String {
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return "\(r(latitude)),\(r(longitude))"
    }
}

/// Units-only record, written by the app on every successful load — unlike the
/// device-location record, which only follows the device place. Matches the
/// app's copy in `Weather/Services/WidgetSharing.swift`.
nonisolated struct WidgetUnitPrefs: Codable {
    let temperatureUnit: String
    let windSpeedUnit: String
    let precipitationUnit: String
    /// The app's clock setting ("system" | "twelveHour" | "twentyFourHour").
    var timeFormat: String? = nil
}

extension WeatherSnapshotStore {
    private static var locationKey: String { "weather_widget_location_v1" }
    private static var unitPrefsKey: String { "weather_widget_unit_prefs_v1" }

    static func readLocation() -> WidgetLocation? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: locationKey) else { return nil }
        return try? JSONDecoder().decode(WidgetLocation.self, from: data)
    }

    static func readUnitPrefs() -> WidgetUnitPrefs? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: unitPrefsKey) else { return nil }
        return try? JSONDecoder().decode(WidgetUnitPrefs.self, from: data)
    }

    static func cache(_ snapshot: WeatherWidgetSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults(suiteName: appGroup)?.set(data, forKey: "weather_widget_snapshot_v1")
    }
}

// MARK: - Fetcher

enum WidgetWeatherFetcher {
    /// Several placed widgets reload together and would each send the same
    /// request; one fetch per place answers all of them.
    private static var inFlight: [String: Task<WeatherWidgetSnapshot?, Never>] = [:]

    /// A fresh snapshot for the place, or nil on any failure (the caller
    /// falls back to the last usable one).
    static func fetch(_ loc: WidgetLocation) async -> WeatherWidgetSnapshot? {
        let key = "\(loc.placeID)|\(loc.temperatureUnit)"
        if let running = inFlight[key] { return await running.value }
        let task = Task { await fetchOnce(loc) }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    private static func fetchOnce(_ loc: WidgetLocation) async -> WeatherWidgetSnapshot? {
        // NBM temperatures ride alongside for US locations, matching the app's
        // overlay (best_match is raw GFS there and runs hot on daily highs).
        async let overlay = fetchNBM(loc)
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            .init(name: "latitude", value: String(loc.latitude)),
            .init(name: "longitude", value: String(loc.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,is_day"),
            .init(name: "hourly", value: "temperature_2m,weather_code,is_day"),
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min,weather_code,sunrise,sunset"),
            .init(name: "temperature_unit", value: loc.temperatureUnit),
            .init(name: "timezone", value: "auto"),
            // Absolute instants, so the hour a clock falls back is two hours
            // rather than one stamp parsed twice.
            .init(name: "timeformat", value: "unixtime"),
            .init(name: "forecast_days", value: "7")
        ]
        guard let url = components?.url else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            var decoded = try JSONDecoder().decode(Response.self, from: data)
            if let nbm = await overlay { apply(nbm, to: &decoded) }
            return build(decoded, loc: loc, now: Date())
        } catch {
            return nil
        }
    }

    /// `NBMOverlay.covers`, mirrored: a place known to be outside the US never
    /// asks, and the rough grid box gates the rest. The blend's grid reaches
    /// into Canada and Mexico, so without the country check a widget for
    /// Vancouver spliced numbers the app never would.
    private static func nbmCovers(_ loc: WidgetLocation) -> Bool {
        if let cc = loc.countryCode?.uppercased(), cc != "US" { return false }
        return (23.0...51.0).contains(loc.latitude) && ((-127.0)...(-65.0)).contains(loc.longitude)
    }

    /// The NBM slice the widget shows: hourly temperatures plus daily
    /// highs/lows. Nil outside likely US coverage or on any failure — the
    /// best-match numbers stand in that case.
    private static func fetchNBM(_ loc: WidgetLocation) async -> NBMResponse? {
        guard nbmCovers(loc) else { return nil }
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            .init(name: "latitude", value: String(loc.latitude)),
            .init(name: "longitude", value: String(loc.longitude)),
            .init(name: "models", value: "ncep_nbm_conus"),
            .init(name: "hourly", value: "temperature_2m"),
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            .init(name: "temperature_unit", value: loc.temperatureUnit),
            .init(name: "timezone", value: "auto"),
            .init(name: "timeformat", value: "unixtime"),
            .init(name: "forecast_days", value: "7")
        ]
        guard let url = components?.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { return nil }
        return try? JSONDecoder().decode(NBMResponse.self, from: data)
    }

    /// Splices NBM values over the best-match arrays by matching stamps, as
    /// the app's `applyNBM` does; null elements and unmatched stamps keep the
    /// best-match value. The current reading is left alone, exactly as the
    /// app leaves it.
    private static func apply(_ nbm: NBMResponse, to r: inout Response) {
        var hourIndex: [Int: Int] = [:]
        for (i, t) in r.hourly.time.enumerated() where hourIndex[t] == nil { hourIndex[t] = i }
        if let temps = nbm.hourly.temperature_2m {
            for (j, t) in nbm.hourly.time.enumerated() {
                guard j < temps.count, let v = temps[j], let i = hourIndex[t],
                      r.hourly.temperature_2m.indices.contains(i) else { continue }
                r.hourly.temperature_2m[i] = v
            }
        }
        var dayIndex: [Int: Int] = [:]
        for (i, t) in r.daily.time.enumerated() where dayIndex[t] == nil { dayIndex[t] = i }
        for (j, t) in nbm.daily.time.enumerated() {
            guard let i = dayIndex[t] else { continue }
            if let maxs = nbm.daily.temperature_2m_max, j < maxs.count, let v = maxs[j],
               r.daily.temperature_2m_max.indices.contains(i) {
                r.daily.temperature_2m_max[i] = v
            }
            if let mins = nbm.daily.temperature_2m_min, j < mins.count, let v = mins[j],
               r.daily.temperature_2m_min.indices.contains(i) {
                r.daily.temperature_2m_min[i] = v
            }
        }
    }

    // MARK: Wire format

    private struct Response: Decodable {
        let timezone: String
        let current: Current
        // `var`: the NBM overlay splices into these.
        var hourly: Hourly
        var daily: Daily

        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code: Int
            let is_day: Int
        }
        // `var` fields are the ones the NBM overlay may splice into.
        struct Hourly: Decodable {
            let time: [Int]
            var temperature_2m: [Double?]
            let weather_code: [Int?]
            let is_day: [Int?]
        }
        struct Daily: Decodable {
            let time: [Int]
            var temperature_2m_max: [Double?]
            var temperature_2m_min: [Double?]
            let weather_code: [Int?]
            let sunrise: [Int?]?
            let sunset: [Int?]?
        }
    }

    /// NBM answers, element-optional because Open-Meteo returns null where the
    /// blend has no value and a null must fall back to best-match, not zero.
    private struct NBMResponse: Decodable {
        struct Hourly: Decodable {
            let time: [Int]
            let temperature_2m: [Double?]?
        }
        struct Daily: Decodable {
            let time: [Int]
            let temperature_2m_max: [Double?]?
            let temperature_2m_min: [Double?]?
        }
        let hourly: Hourly
        let daily: Daily
    }

    /// The snapshot the app would bake from the same numbers
    /// (`WeatherWidgetSnapshot.make(from:)`), down to the readings ahead.
    private static func build(_ r: Response, loc: WidgetLocation, now: Date) -> WeatherWidgetSnapshot {
        let tz = TimeZone(identifier: r.timezone) ?? .current
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let clock = WidgetClock(timezone: tz, format: WeatherSnapshotStore.readUnitPrefs()?.timeFormat)

        struct Day {
            let date: Date
            let code: Int
            let high: Double?
            let low: Double?
            let sunrise: Date?
            let sunset: Date?
        }
        let days: [Day] = r.daily.time.indices.map { i in
            Day(date: Date(timeIntervalSince1970: TimeInterval(r.daily.time[i])),
                code: (r.daily.weather_code[safe: i] ?? nil) ?? 0,
                high: r.daily.temperature_2m_max[safe: i] ?? nil,
                low: r.daily.temperature_2m_min[safe: i] ?? nil,
                sunrise: (r.daily.sunrise?[safe: i] ?? nil).map { Date(timeIntervalSince1970: TimeInterval($0)) },
                sunset: (r.daily.sunset?[safe: i] ?? nil).map { Date(timeIntervalSince1970: TimeInterval($0)) })
        }
        func day(containing date: Date) -> Day? {
            days.first { cal.isDate($0.date, inSameDayAs: date) }
        }

        let isDay = r.current.is_day == 1
        let kind = WidgetConditions.kind(code: r.current.weather_code)
        let current = r.current.temperature_2m
        // The hero's range: today's, falling back to the reading itself.
        let today = day(containing: now) ?? days.first
        let high = degree(today?.high ?? current)
        let low = degree(today?.low ?? current)
        let phase = WidgetSky.phase(now: now, sunrise: today?.sunrise, sunset: today?.sunset, isDay: isDay)

        // The hours ahead, each as the hero would show it once nearest.
        let windowStart = now.addingTimeInterval(-3600)
        let windowEnd = now.addingTimeInterval(18 * 3600)
        var readings: [WeatherWidgetReading] = []
        for i in r.hourly.time.indices {
            let date = Date(timeIntervalSince1970: TimeInterval(r.hourly.time[i]))
            guard date >= windowStart, date <= windowEnd,
                  let temp = r.hourly.temperature_2m[safe: i] ?? nil else { continue }
            let code = (r.hourly.weather_code[safe: i] ?? nil) ?? 0
            let dayHour = ((r.hourly.is_day[safe: i] ?? nil) ?? 1) == 1
            let hourKind = WidgetConditions.kind(code: code)
            let itsDay = day(containing: date) ?? today
            let hourPhase = WidgetSky.phase(now: date, sunrise: itsDay?.sunrise,
                                            sunset: itsDay?.sunset, isDay: dayHour)
            readings.append(WeatherWidgetReading(
                date: date,
                time: clock.hour(date),
                symbol: WidgetConditions.symbol(code: code, isDay: dayHour),
                temp: degree(temp),
                conditionText: WidgetConditions.description(code: code),
                highText: degree(itsDay?.high ?? temp),
                lowText: degree(itsDay?.low ?? temp),
                skyHexes: WidgetSky.gradientHexes(phase: hourPhase, kind: hourKind),
                accentHex: WidgetConditions.accentHex(kind: hourKind, isDay: dayHour)))
        }
        let start = readings.firstIndex { $0.date >= now.addingTimeInterval(-3600) } ?? 0
        let hours = readings[start...].prefix(6).map(\.hour)

        // Daily outlook for the large widget, from today.
        let outlook = days.filter { day in
            cal.isDate(day.date, inSameDayAs: now) || day.date > now
        }.prefix(6).enumerated().map { i, d in
            WeatherWidgetDay(
                name: i == 0 ? "Today" : clock.weekday(d.date),
                symbol: WidgetConditions.symbol(code: d.code, isDay: true),
                low: degree(d.low ?? 0),
                high: degree(d.high ?? 0),
                conditionText: WidgetConditions.description(code: d.code),
                date: d.date)
        }

        return WeatherWidgetSnapshot(
            locationName: loc.name,
            temperatureText: degree(current),
            conditionSymbol: WidgetConditions.symbol(code: r.current.weather_code, isDay: isDay),
            conditionText: WidgetConditions.description(code: r.current.weather_code),
            highLowText: "H:\(high)  L:\(low)",
            highText: high,
            lowText: low,
            skyHexes: WidgetSky.gradientHexes(phase: phase, kind: kind),
            accentHex: WidgetConditions.accentHex(kind: kind, isDay: isDay),
            aqiText: nil,
            aqiAlert: false,
            hours: Array(hours),
            days: Array(outlook),
            updatedAt: now,
            readings: readings,
            temperatureUnit: loc.temperatureUnit,
            timezone: tz.identifier,
            placeID: loc.placeID,
            source: "classic")
    }

    /// `Fmt.tempDegree`: the app's rounding, so a 72.5 is 73 everywhere.
    private static func degree(_ value: Double) -> String { "\(Int(value.rounded()))°" }
}

/// The app's `Fmt.hour` and `Fmt.weekday`, following the app's own clock
/// setting when it has shared one. "System" follows the device's 12 or 24
/// hour preference, so a 24-hour reader never sees "2PM".
nonisolated struct WidgetClock {
    private let hourFormatter: DateFormatter
    private let weekdayFormatter: DateFormatter

    init(timezone: TimeZone, format: String?) {
        let locale = Locale.current
        let hour = DateFormatter()
        hour.locale = locale
        hour.timeZone = timezone
        switch format {
        case "twelveHour": hour.dateFormat = "ha"
        case "twentyFourHour": hour.dateFormat = "HH"
        default:
            let cycle = locale.hourCycle
            if cycle == .oneToTwelve || cycle == .zeroToEleven {
                hour.setLocalizedDateFormatFromTemplate("ha")
            } else {
                hour.dateFormat = "HH"
            }
        }
        hourFormatter = hour

        let weekday = DateFormatter()
        weekday.locale = locale
        weekday.timeZone = timezone
        weekday.dateFormat = "EEE"
        weekdayFormatter = weekday
    }

    func hour(_ date: Date) -> String {
        hourFormatter.string(from: date).replacingOccurrences(of: " ", with: "")
    }

    func weekday(_ date: Date) -> String { weekdayFormatter.string(from: date) }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - WMO conditions (mirror of the app's WeatherCondition)

enum WidgetConditions {
    enum Kind {
        case clear, mainlyClear, partlyCloudy, overcast, fog
        case drizzle, rain, freezingRain, snow, snowGrains, showers, snowShowers
        case thunderstorm, thunderstormHail, unknown
    }

    static func kind(code: Int) -> Kind {
        switch code {
        case 0: return .clear
        case 1: return .mainlyClear
        case 2: return .partlyCloudy
        case 3: return .overcast
        case 45, 48: return .fog
        case 51, 53, 55: return .drizzle
        case 56, 57: return .freezingRain
        case 61, 63, 65: return .rain
        case 66, 67: return .freezingRain
        case 71, 73, 75: return .snow
        case 77: return .snowGrains
        case 80, 81, 82: return .showers
        case 85, 86: return .snowShowers
        case 95: return .thunderstorm
        case 96, 99: return .thunderstormHail
        default: return .unknown
        }
    }

    static func symbol(code: Int, isDay: Bool) -> String {
        switch kind(code: code) {
        case .clear:           return isDay ? "sun.max.fill" : "moon.stars.fill"
        case .mainlyClear:     return isDay ? "sun.max.fill" : "moon.fill"
        case .partlyCloudy:    return isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case .overcast:        return "cloud.fill"
        case .fog:             return isDay ? "sun.haze.fill" : "cloud.fog.fill"
        case .drizzle:         return "cloud.drizzle.fill"
        case .rain:            return "cloud.rain.fill"
        case .freezingRain:    return "cloud.sleet.fill"
        case .snow, .snowGrains: return "cloud.snow.fill"
        case .showers:         return isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case .snowShowers:     return "cloud.snow.fill"
        case .thunderstorm:    return "cloud.bolt.rain.fill"
        case .thunderstormHail: return "cloud.bolt.fill"
        case .unknown:         return "cloud.fill"
        }
    }

    static func description(code: Int) -> String {
        switch code {
        case 0: return "Clear"
        case 1: return "Mainly Clear"
        case 2: return "Partly Cloudy"
        case 3: return "Overcast"
        case 45: return "Fog"
        case 48: return "Rime Fog"
        case 51: return "Light Drizzle"
        case 53: return "Drizzle"
        case 55: return "Heavy Drizzle"
        case 56, 57: return "Freezing Drizzle"
        case 61: return "Light Rain"
        case 63: return "Rain"
        case 65: return "Heavy Rain"
        case 66, 67: return "Freezing Rain"
        case 71: return "Light Snow"
        case 73: return "Snow"
        case 75: return "Heavy Snow"
        case 77: return "Snow Grains"
        case 80: return "Light Showers"
        case 81: return "Showers"
        case 82: return "Violent Showers"
        case 85: return "Snow Showers"
        case 86: return "Heavy Snow Showers"
        case 95: return "Thunderstorm"
        case 96: return "Thunderstorm, Hail"
        case 99: return "Severe Thunderstorm"
        default: return "—"
        }
    }

    static func accentHex(kind: Kind, isDay: Bool) -> UInt {
        switch kind {
        case .thunderstorm, .thunderstormHail: return 0xC9B6FF
        case .snow, .snowGrains, .snowShowers: return 0xCFE5FF
        case .clear, .mainlyClear:             return isDay ? 0xFFD66B : 0xBFD3FF
        case .rain, .drizzle, .showers, .freezingRain: return 0x8FD0FF
        default:                               return isDay ? 0xEAF2FF : 0xBFD3FF
        }
    }
}

// MARK: - Sky palette (mirror of the app's SkyPalette / DayPhase)

enum WidgetSky {
    /// Where the sun is, estimated from the day's sunrise and sunset, as the
    /// app's SunEstimate does: enough to colour the sky hour by hour rather
    /// than in four fixed phases.
    struct Phase {
        var elevation: Double
        var morning: Bool
        var daylight: Double { WidgetSky.smooth(-8, 6, elevation) }
    }

    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    static func phase(now: Date, sunrise: Date?, sunset: Date?, isDay: Bool) -> Phase {
        guard let sunrise, let sunset, sunset > sunrise else {
            return Phase(elevation: isDay ? 35 : -30, morning: false)
        }
        let length = sunset.timeIntervalSince(sunrise)
        let noon = min(max(25 + (length / 3600 - 9) * 7.5, 12), 88) * .pi / 180
        if now >= sunrise && now <= sunset {
            let f = now.timeIntervalSince(sunrise) / length
            return Phase(elevation: asin(sin(noon) * sin(.pi * f)) * 180 / .pi, morning: f < 0.5)
        }
        let sinceSet = abs(now.timeIntervalSince(sunset))
        let toRise = min(abs(now.timeIntervalSince(sunrise)),
                         abs(now.timeIntervalSince(sunrise.addingTimeInterval(86_400))))
        let rate = sin(noon) * .pi / length * 180 / .pi
        return Phase(elevation: max(-40, -rate * min(sinceSet, toRise)), morning: toRise < sinceSet)
    }

    private static func ramp(_ x: Double, _ keys: [(Double, UInt)]) -> UInt {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if x <= first.0 { return first.1 }
        if x >= last.0 { return last.1 }
        for i in 1..<keys.count where x <= keys[i].0 {
            let (a, b) = (keys[i - 1], keys[i])
            return mixHex(a.1, b.1, (x - a.0) / (b.0 - a.0))
        }
        return last.1
    }

    /// The clear sky (top to bottom) with the sun at this height. The same
    /// keys as the app's SkyPalette.clearStops.
    private static func clearPalette(_ phase: Phase) -> [UInt] {
        let e = phase.elevation
        let top = ramp(e, [(-18, 0x0A1230), (-12, 0x0C1638), (-6, 0x17295F), (-3, 0x1E376B),
                           (0, 0x2F4E8C), (4, 0x3F6DB4), (10, 0x3F7FD6), (25, 0x3D86E6), (60, 0x2C74DE)])
        var mid = ramp(e, [(-18, 0x152149), (-12, 0x1B2A5C), (-6, 0x3F4C86), (-3, 0x73557F),
                           (0, 0x9A7E9C), (4, 0x9DB2D2), (10, 0x7BAEE6), (25, 0x68A4E8), (60, 0x5A9AE8)])
        var bottom = ramp(e, [(-18, 0x223560), (-12, 0x3A4A7E), (-6, 0x9A6E86), (-3, 0xE89A63),
                              (0, 0xF4AC6E), (4, 0xF2CDA2), (10, 0xD6E0EC), (25, 0xBCD7F1), (60, 0xB2D2F2)])
        if phase.morning {
            let w = 1 - smooth(4, 12, abs(e))
            mid = mixHex(mid, 0xDCA7BA, 0.20 * w)
            bottom = mixHex(bottom, 0xF3B9B0, 0.28 * w)
        }
        return [top, mid, bottom]
    }

    /// The weather's mood colour dims with the daylight, so an overcast
    /// night is dark, not grey.
    private static func tinted(_ base: [UInt], _ mood: UInt, _ strength: Double, _ phase: Phase) -> [UInt] {
        guard strength > 0 else { return base }
        let lit = mixHex(mixHex(mood, 0x000000, 0.70), mood, phase.daylight)
        return base.map { mixHex($0, lit, strength) }
    }

    static func gradientHexes(phase: Phase, kind: WidgetConditions.Kind) -> [UInt] {
        let (moodColor, strength) = mood(kind)
        return tinted(clearPalette(phase), moodColor, strength, phase)
    }

    private static func mood(_ kind: WidgetConditions.Kind) -> (UInt, Double) {
        switch kind {
        case .clear, .mainlyClear, .unknown:           return (0x000000, 0)
        case .partlyCloudy:                            return (0x9AA6B4, 0.16)
        case .overcast, .fog:                          return (0x8C949D, 0.50)
        case .drizzle, .rain, .showers, .freezingRain: return (0x515E6B, 0.55)
        case .snow, .snowGrains, .snowShowers:         return (0xB3BDC9, 0.40)
        case .thunderstorm, .thunderstormHail:         return (0x2B3440, 0.72)
        }
    }

    private static func mixHex(_ a: UInt, _ b: UInt, _ t: Double) -> UInt {
        let t = min(max(t, 0), 1)
        func chan(_ v: UInt, _ shift: UInt) -> Double { Double((v >> shift) & 0xFF) }
        let r = chan(a, 16) + (chan(b, 16) - chan(a, 16)) * t
        let g = chan(a, 8) + (chan(b, 8) - chan(a, 8)) * t
        let bl = chan(a, 0) + (chan(b, 0) - chan(a, 0)) * t
        return (UInt(r.rounded()) << 16) | (UInt(g.rounded()) << 8) | UInt(bl.rounded())
    }
}
