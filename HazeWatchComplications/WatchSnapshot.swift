//
//  WatchSnapshot.swift
//  HazeWatch
//
//  The watch's copy of the shared snapshot, plus its own minimal fetch. Field
//  names and the App Group key match the phone's `WidgetSharing.swift` and the
//  widget's `WidgetSnapshot.swift` byte for byte — that duplication is the
//  project's convention for keeping targets independent. This file itself is
//  compiled by both the watch app and its complications, as two identical
//  copies (HazeWatch/ and HazeWatchComplications/); keep them identical.
//
//  "Now" follows the phone app's own rule (`WeatherBundle.currentReading(at:)`,
//  mirrored in `resolved(at:)`): the fetched reading while it is fresh, then
//  the forecast hour nearest the clock. So the wrist, the widget and the
//  phone's hero agree at any moment, not just at the moment of the fetch.
//

import Foundation

nonisolated struct WatchHour: Codable, Hashable {
    let time: String
    let symbol: String
    let temp: String
    var conditionText: String? = nil
}

nonisolated struct WatchDay: Codable, Hashable {
    let name: String
    let symbol: String
    let low: String
    let high: String
    var conditionText: String? = nil
    var date: Date? = nil
}

/// One forecast hour as it reads when it stands for "now".
nonisolated struct WatchReading: Codable, Hashable {
    let date: Date
    let time: String
    let symbol: String
    let temp: String
    let conditionText: String
    let highText: String
    let lowText: String
    let skyHexes: [UInt]
    let accentHex: UInt

    var hour: WatchHour {
        WatchHour(time: time, symbol: symbol, temp: temp, conditionText: conditionText)
    }
}

nonisolated struct WatchSnapshot: Codable, Hashable {
    let locationName: String
    let temperatureText: String
    let conditionSymbol: String
    let conditionText: String
    let highLowText: String
    let highText: String
    let lowText: String
    let skyHexes: [UInt]
    let accentHex: UInt
    let aqiText: String?
    let aqiAlert: Bool
    let hours: [WatchHour]
    let days: [WatchDay]?
    let updatedAt: Date
    var readings: [WatchReading]? = nil
    var temperatureUnit: String? = nil
    var timezone: String? = nil
    var placeID: String? = nil
    var source: String? = nil

    static let placeholder = WatchSnapshot(
        locationName: "Haze",
        temperatureText: "—°",
        conditionSymbol: "cloud.sun.fill",
        conditionText: "Loading",
        highLowText: "",
        highText: "—°",
        lowText: "—°",
        skyHexes: [0x3D86E6, 0x68A4E8, 0xBCD7F1],
        accentHex: 0xFFD66B,
        aqiText: nil,
        aqiAlert: false,
        hours: [],
        days: nil,
        updatedAt: .distantPast)
}

// MARK: - "Now", by the phone app's rule

extension WatchSnapshot {
    /// Mirrors `WeatherBundle.currentFreshness`.
    nonisolated static let currentFreshness: TimeInterval = 45 * 60

    /// The reading for `now`, mirroring `WeatherBundle.currentReading(at:)`
    /// line for line: the fetched reading while it is fresh, then the
    /// forecast hour nearest the clock, provided one lies within ninety
    /// minutes. Nil means the fetched reading still stands.
    func reading(at now: Date) -> WatchReading? {
        guard now.timeIntervalSince(updatedAt) > Self.currentFreshness,
              let readings,
              let nearest = readings.min(by: {
                  abs($0.date.timeIntervalSince(now)) < abs($1.date.timeIntervalSince(now))
              }),
              abs(nearest.date.timeIntervalSince(now)) < 90 * 60 else { return nil }
        return nearest
    }

    /// The snapshot as it reads at `now`: the headline by the rule above, the
    /// hour list from the hour in progress (the phone's `upcomingHours`), and
    /// the outlook from today.
    func resolved(at now: Date) -> WatchSnapshot {
        var strip = hours
        if let readings, !readings.isEmpty {
            let start = readings.firstIndex { $0.date >= now.addingTimeInterval(-3600) } ?? 0
            strip = readings[start...].prefix(6).map(\.hour)
        }
        let r = reading(at: now)
        return WatchSnapshot(
            locationName: locationName,
            temperatureText: r?.temp ?? temperatureText,
            conditionSymbol: r?.symbol ?? conditionSymbol,
            conditionText: r?.conditionText ?? conditionText,
            highLowText: r.map { "H:\($0.highText)  L:\($0.lowText)" } ?? highLowText,
            highText: r?.highText ?? highText,
            lowText: r?.lowText ?? lowText,
            skyHexes: r?.skyHexes ?? skyHexes,
            accentHex: r?.accentHex ?? accentHex,
            aqiText: aqiText,
            aqiAlert: aqiAlert,
            hours: strip,
            days: days.map { Self.outlook($0, at: now) },
            updatedAt: updatedAt,
            readings: readings,
            temperatureUnit: temperatureUnit,
            timezone: timezone,
            placeID: placeID,
            source: source)
    }

    private static func outlook(_ days: [WatchDay], at now: Date) -> [WatchDay] {
        var remaining: [WatchDay] = []
        for (i, day) in days.enumerated() {
            let end = i + 1 < days.count ? days[i + 1].date : day.date?.addingTimeInterval(24 * 3600)
            if let end, end <= now { continue }
            remaining.append(day)
        }
        guard remaining.count < days.count, let first = remaining.first else { return days }
        remaining[0] = WatchDay(name: "Today", symbol: first.symbol, low: first.low,
                                high: first.high, conditionText: first.conditionText,
                                date: first.date)
        return remaining
    }

    /// The moments after `now` at which `resolved(at:)` reads differently,
    /// each a millisecond past its boundary (every rule here is strict at its
    /// edge) so the entry reads the far side of it.
    func changeDates(after now: Date, through end: Date) -> [Date] {
        var marks: [Date] = [updatedAt.addingTimeInterval(Self.currentFreshness)]
        for r in readings ?? [] {
            marks.append(r.date)
            marks.append(r.date.addingTimeInterval(30 * 60))
        }
        if let last = readings?.last { marks.append(last.date.addingTimeInterval(90 * 60)) }
        marks.append(contentsOf: (days ?? []).compactMap(\.date))
        return Set(marks.map { $0.addingTimeInterval(0.001) })
            .filter { $0 > now && $0 <= end }
            .sorted()
    }

    /// One entry per change between `now` and `end`, each already resolved.
    func timeline(from now: Date, through end: Date) -> [(date: Date, snapshot: WatchSnapshot)] {
        var entries = [(date: now, snapshot: resolved(at: now))]
        for date in changeDates(after: now, through: end) {
            let next = resolved(at: date)
            if next != entries[entries.count - 1].snapshot {
                entries.append((date: date, snapshot: next))
            }
        }
        return entries
    }
}

nonisolated struct WatchLocation: Codable {
    let latitude: Double
    let longitude: Double
    let name: String
    let timezone: String
    let temperatureUnit: String
    let windSpeedUnit: String
    let precipitationUnit: String
    var countryCode: String? = nil

    /// `Place.id`'s formula, so a record can be matched to its place.
    var placeID: String {
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return "\(r(latitude)),\(r(longitude))"
    }
}

/// The phone's current units and clock, filed on every load.
nonisolated struct WatchUnitPrefs: Decodable {
    let temperatureUnit: String
    let windSpeedUnit: String
    let timeFormat: String?
}

nonisolated enum WatchSnapshotStore {
    static let appGroup = "group.com.aniketh.Weather"
    private static let snapshotKey = "weather_widget_snapshot_v1"
    private static let locationKey = "weather_widget_location_v1"

    private static let unitPrefsKey = "weather_widget_unit_prefs_v1"

    /// Older than this and the watch fetches a forecast of its own; the
    /// record it has stays up meanwhile. The phone app's own freshness: until
    /// then the phone's page still shows these exact numbers (a station
    /// report included), and a fetch of the watch's own could only disagree
    /// with it. A WeatherNext record, which the watch can't fetch again, is
    /// followed along its own hours for longer.
    static let ownFetchAge: TimeInterval = WatchSnapshot.currentFreshness
    private static let weatherNextFetchAge: TimeInterval = 3 * 60 * 60
    /// Older than this and the record says when it's from.
    static let staleAge: TimeInterval = 45 * 60
    /// Past this a record is too old to show as today's weather.
    private static let maxAge: TimeInterval = 12 * 60 * 60

    /// What the phone (or the watch's own fetch) last filed, for up to half a
    /// day, provided it is in the units the phone is set to now. An hour-old
    /// reading is still the best thing to show while a new one is on its
    /// way; a blank face never is, but a Fahrenheit number under a Celsius
    /// setting is worse than either.
    static func readShared() -> WatchSnapshot? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: snapshotKey),
              let snapshot = try? JSONDecoder().decode(WatchSnapshot.self, from: data),
              Date().timeIntervalSince(snapshot.updatedAt) < maxAge
        else { return nil }
        if let unit = readUnitPrefs()?.temperatureUnit,
           let recorded = snapshot.temperatureUnit ?? readLocation()?.temperatureUnit,
           recorded != unit { return nil }
        return snapshot
    }

    /// Whether a record is recent enough that fetching would only repeat it.
    static func isFresh(_ snapshot: WatchSnapshot, at now: Date = Date()) -> Bool {
        now.timeIntervalSince(snapshot.updatedAt) < fetchAge(of: snapshot)
    }

    private static func fetchAge(of snapshot: WatchSnapshot) -> TimeInterval {
        snapshot.source == "weatherNext" ? weatherNextFetchAge : ownFetchAge
    }

    /// When a complication timeline should next be rebuilt: when the record
    /// falls due for a fetch, but never sooner than half an hour out, which
    /// keeps a run of failed fetches inside the daily budget.
    static func nextReload(for snapshot: WatchSnapshot, after now: Date) -> Date {
        max(snapshot.updatedAt.addingTimeInterval(fetchAge(of: snapshot)),
            now.addingTimeInterval(30 * 60))
    }

    /// The phone's current units, which it files on every load (the place
    /// record only follows the device location).
    static func readUnitPrefs() -> WatchUnitPrefs? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: unitPrefsKey) else { return nil }
        return try? JSONDecoder().decode(WatchUnitPrefs.self, from: data)
    }

    static func readLocation() -> WatchLocation? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: locationKey) else { return nil }
        return try? JSONDecoder().decode(WatchLocation.self, from: data)
    }

    static func cache(_ snapshot: WatchSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults(suiteName: appGroup)?.set(data, forKey: snapshotKey)
    }

    /// NBM answers, element-optional because Open-Meteo returns null where the
    /// blend has no value and a null must fall back to best-match, not zero.
    private struct NBMWire: Decodable {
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

    /// The phone's `NBMOverlay.covers`: a place known to be outside the US
    /// never asks, and the rough grid box gates the rest.
    private static func nbmCovers(_ loc: WatchLocation) -> Bool {
        if let cc = loc.countryCode?.uppercased(), cc != "US" { return false }
        return (23.0...51.0).contains(loc.latitude) && ((-127.0)...(-65.0)).contains(loc.longitude)
    }

    /// NBM temperature overlay for US locations — the calibrated blend the NWS
    /// forecast tracks; Open-Meteo's default best_match is raw GFS in the US
    /// and runs hot on daily highs. Nil outside likely coverage or on failure.
    private static func fetchNBM(_ loc: WatchLocation) async -> NBMWire? {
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
            .init(name: "forecast_days", value: "2"),
        ]
        guard let url = components?.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { return nil }
        return try? JSONDecoder().decode(NBMWire.self, from: data)
    }

    /// One small Open-Meteo request for the phone's location — the same
    /// single-location shape the widget uses, so watch usage can't multiply
    /// into rate-limit territory. The numbers are the phone's Classic ones:
    /// best-match current reading (which the phone's NBM overlay leaves
    /// alone too), NBM over the hours and the days, the same rounding.
    static func fetchOwn() async -> WatchSnapshot? {
        guard let stored = readLocation() else { return nil }
        // The place as last filed, in the units the phone is set to now.
        let prefs = readUnitPrefs()
        let loc = prefs.map {
            WatchLocation(latitude: stored.latitude, longitude: stored.longitude, name: stored.name,
                          timezone: stored.timezone, temperatureUnit: $0.temperatureUnit,
                          windSpeedUnit: $0.windSpeedUnit, precipitationUnit: stored.precipitationUnit,
                          countryCode: stored.countryCode)
        } ?? stored
        // NBM temperatures ride alongside for US locations, matching the phone
        // app's overlay (best_match is raw GFS there and runs hot on highs).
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
            .init(name: "forecast_days", value: "2"),
        ]
        guard let url = components?.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { return nil }

        struct Wire: Decodable {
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
            let timezone: String
            let current: Current
            // `var`: the NBM overlay splices into these.
            var hourly: Hourly
            var daily: Daily
        }
        guard var wire = try? JSONDecoder().decode(Wire.self, from: data) else { return nil }

        // Splice NBM values in by matching stamps; null elements and
        // unmatched stamps keep the best-match value.
        if let nbm = await overlay {
            var hourIndex: [Int: Int] = [:]
            for (i, t) in wire.hourly.time.enumerated() where hourIndex[t] == nil { hourIndex[t] = i }
            if let temps = nbm.hourly.temperature_2m {
                for (j, t) in nbm.hourly.time.enumerated() {
                    guard j < temps.count, let v = temps[j], let i = hourIndex[t],
                          wire.hourly.temperature_2m.indices.contains(i) else { continue }
                    wire.hourly.temperature_2m[i] = v
                }
            }
            var dayIndex: [Int: Int] = [:]
            for (i, t) in wire.daily.time.enumerated() where dayIndex[t] == nil { dayIndex[t] = i }
            for (j, t) in nbm.daily.time.enumerated() {
                guard let i = dayIndex[t] else { continue }
                if let maxs = nbm.daily.temperature_2m_max, j < maxs.count, let v = maxs[j],
                   wire.daily.temperature_2m_max.indices.contains(i) {
                    wire.daily.temperature_2m_max[i] = v
                }
                if let mins = nbm.daily.temperature_2m_min, j < mins.count, let v = mins[j],
                   wire.daily.temperature_2m_min.indices.contains(i) {
                    wire.daily.temperature_2m_min[i] = v
                }
            }
        }

        let now = Date()
        let tz = TimeZone(identifier: wire.timezone) ?? .current
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let clock = WatchClock(timezone: tz, format: prefs?.timeFormat)
        func degree(_ v: Double) -> String { "\(Int(v.rounded()))°" }
        func instant(_ t: Int?) -> Date? { t.map { Date(timeIntervalSince1970: TimeInterval($0)) } }

        struct Day {
            let date: Date
            let high: Double?
            let low: Double?
            let sunrise: Date?
            let sunset: Date?
        }
        let days: [Day] = wire.daily.time.indices.map { i in
            Day(date: Date(timeIntervalSince1970: TimeInterval(wire.daily.time[i])),
                high: wire.daily.temperature_2m_max[safe: i] ?? nil,
                low: wire.daily.temperature_2m_min[safe: i] ?? nil,
                sunrise: instant(wire.daily.sunrise?[safe: i] ?? nil),
                sunset: instant(wire.daily.sunset?[safe: i] ?? nil))
        }
        func day(containing date: Date) -> Day? {
            days.first { cal.isDate($0.date, inSameDayAs: date) }
        }

        // The hours ahead, each as the phone's hero would show it once nearest.
        var readings: [WatchReading] = []
        for i in wire.hourly.time.indices {
            let date = Date(timeIntervalSince1970: TimeInterval(wire.hourly.time[i]))
            guard date >= now.addingTimeInterval(-3600), date <= now.addingTimeInterval(18 * 3600),
                  let temp = wire.hourly.temperature_2m[safe: i] ?? nil else { continue }
            let code = (wire.hourly.weather_code[safe: i] ?? nil) ?? 0
            let isDayHour = ((wire.hourly.is_day[safe: i] ?? nil) ?? 1) == 1
            let itsDay = day(containing: date) ?? days.first
            let phase = WatchSky.phase(now: date, sunrise: itsDay?.sunrise,
                                       sunset: itsDay?.sunset, isDay: isDayHour)
            readings.append(WatchReading(
                date: date,
                time: clock.hour(date),
                symbol: WatchConditions.symbol(code: code, isDay: isDayHour),
                temp: degree(temp),
                conditionText: WatchConditions.description(code: code),
                highText: degree(itsDay?.high ?? temp),
                lowText: degree(itsDay?.low ?? temp),
                skyHexes: WatchSky.gradientHexes(phase: phase, code: code),
                accentHex: WatchConditions.accentHex(code: code, isDay: isDayHour)))
        }
        let start = readings.firstIndex { $0.date >= now.addingTimeInterval(-3600) } ?? 0
        let hours = readings[start...].prefix(6).map(\.hour)

        let code = wire.current.weather_code
        let isDay = wire.current.is_day == 1
        let today = day(containing: now) ?? days.first
        let high = degree(today?.high ?? wire.current.temperature_2m)
        let low = degree(today?.low ?? wire.current.temperature_2m)
        let phase = WatchSky.phase(now: now, sunrise: today?.sunrise, sunset: today?.sunset, isDay: isDay)

        let snapshot = WatchSnapshot(
            locationName: loc.name,
            temperatureText: degree(wire.current.temperature_2m),
            conditionSymbol: WatchConditions.symbol(code: code, isDay: isDay),
            conditionText: WatchConditions.description(code: code),
            highLowText: "H:\(high)  L:\(low)",
            highText: high,
            lowText: low,
            skyHexes: WatchSky.gradientHexes(phase: phase, code: code),
            accentHex: WatchConditions.accentHex(code: code, isDay: isDay),
            aqiText: nil,
            aqiAlert: false,
            hours: Array(hours),
            days: nil,
            updatedAt: now,
            readings: readings,
            temperatureUnit: loc.temperatureUnit,
            timezone: tz.identifier,
            placeID: loc.placeID,
            source: "classic")
        // The phone may have sent a newer reading while this was out; its
        // numbers are the better ones.
        if let latest = readShared(), latest.updatedAt >= now { return latest }
        cache(snapshot)
        return snapshot
    }
}

nonisolated private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// The phone's `Fmt.hour`, following the phone's clock setting when it has
/// shared one; "system" follows the watch's own 12 or 24 hour preference.
nonisolated struct WatchClock {
    private let formatter: DateFormatter

    init(timezone: TimeZone, format: String?) {
        let locale = Locale.current
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timezone
        switch format {
        case "twelveHour": f.dateFormat = "ha"
        case "twentyFourHour": f.dateFormat = "HH"
        default:
            let cycle = locale.hourCycle
            if cycle == .oneToTwelve || cycle == .zeroToEleven {
                f.setLocalizedDateFormatFromTemplate("ha")
            } else {
                f.dateFormat = "HH"
            }
        }
        formatter = f
    }

    func hour(_ date: Date) -> String {
        formatter.string(from: date).replacingOccurrences(of: " ", with: "")
    }
}

/// The WMO mapping, mirroring the phone's `WeatherCondition`.
nonisolated enum WatchConditions {
    static func symbol(code: Int, isDay: Bool) -> String {
        switch code {
        case 0:          isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1:          isDay ? "sun.max.fill" : "moon.fill"
        case 2:          isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3:          "cloud.fill"
        case 45, 48:     isDay ? "sun.haze.fill" : "cloud.fog.fill"
        case 51, 53, 55: "cloud.drizzle.fill"
        case 56, 57, 66, 67: "cloud.sleet.fill"
        case 61, 63, 65: "cloud.rain.fill"
        case 71, 73, 75, 77, 85, 86: "cloud.snow.fill"
        case 80, 81, 82: isDay ? "cloud.sun.rain.fill" : "cloud.moon.rain.fill"
        case 95:         "cloud.bolt.rain.fill"
        case 96, 99:     "cloud.bolt.fill"
        default:         "cloud.fill"
        }
    }

    static func description(code: Int) -> String {
        switch code {
        case 0: "Clear"
        case 1: "Mainly Clear"
        case 2: "Partly Cloudy"
        case 3: "Overcast"
        case 45: "Fog"
        case 48: "Rime Fog"
        case 51: "Light Drizzle"
        case 53: "Drizzle"
        case 55: "Heavy Drizzle"
        case 56, 57: "Freezing Drizzle"
        case 61: "Light Rain"
        case 63: "Rain"
        case 65: "Heavy Rain"
        case 66, 67: "Freezing Rain"
        case 71: "Light Snow"
        case 73: "Snow"
        case 75: "Heavy Snow"
        case 77: "Snow Grains"
        case 80: "Light Showers"
        case 81: "Showers"
        case 82: "Violent Showers"
        case 85: "Snow Showers"
        case 86: "Heavy Snow Showers"
        case 95: "Thunderstorm"
        case 96: "Thunderstorm, Hail"
        case 99: "Severe Thunderstorm"
        default: "—"
        }
    }

    static func accentHex(code: Int, isDay: Bool) -> UInt {
        switch code {
        case 95, 96, 99:                         0xC9B6FF
        case 71, 73, 75, 77, 85, 86:             0xCFE5FF
        case 0, 1:                               isDay ? 0xFFD66B : 0xBFD3FF
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82: 0x8FD0FF
        default:                                 isDay ? 0xEAF2FF : 0xBFD3FF
        }
    }
}

/// The phone's `DayPhase` and `SkyPalette`, so a reading the watch fetched
/// itself wears the same sky as one the phone sent.
nonisolated enum WatchSky {
    /// Where the sun is, estimated from the day's sunrise and sunset, as the
    /// app's SunEstimate does: enough to colour the sky hour by hour rather
    /// than in four fixed phases.
    struct Phase {
        var elevation: Double
        var morning: Bool
        var daylight: Double { WatchSky.smooth(-8, 6, elevation) }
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
            return mix(a.1, b.1, (x - a.0) / (b.0 - a.0))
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
            mid = mix(mid, 0xDCA7BA, 0.20 * w)
            bottom = mix(bottom, 0xF3B9B0, 0.28 * w)
        }
        return [top, mid, bottom]
    }

    /// The weather's mood colour dims with the daylight, so an overcast
    /// night is dark, not grey.
    private static func tinted(_ base: [UInt], _ mood: UInt, _ strength: Double, _ phase: Phase) -> [UInt] {
        guard strength > 0 else { return base }
        let lit = mix(mix(mood, 0x000000, 0.70), mood, phase.daylight)
        return base.map { mix($0, lit, strength) }
    }

    static func gradientHexes(phase: Phase, code: Int) -> [UInt] {
        let mood: (color: UInt, strength: Double) = switch code {
        case 2:                      (0x9AA6B4, 0.16)
        case 3, 45, 48:              (0x8C949D, 0.50)
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82:
                                     (0x515E6B, 0.55)
        case 71, 73, 75, 77, 85, 86: (0xB3BDC9, 0.40)
        case 95, 96, 99:             (0x2B3440, 0.72)
        default:                     (0x000000, 0)
        }
        return tinted(clearPalette(phase), mood.color, mood.strength, phase)
    }

    private static func mix(_ a: UInt, _ b: UInt, _ t: Double) -> UInt {
        let t = min(max(t, 0), 1)
        func chan(_ v: UInt, _ shift: UInt) -> Double { Double((v >> shift) & 0xFF) }
        let r = chan(a, 16) + (chan(b, 16) - chan(a, 16)) * t
        let g = chan(a, 8) + (chan(b, 8) - chan(a, 8)) * t
        let bl = chan(a, 0) + (chan(b, 0) - chan(a, 0)) * t
        return (UInt(r.rounded()) << 16) | (UInt(g.rounded()) << 8) | UInt(bl.rounded())
    }
}
