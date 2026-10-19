//
//  WidgetSharing.swift
//  Weather
//
//  A tiny, dependency-free snapshot the app writes into a shared App Group
//  container after every successful forecast load. The home-screen widget reads
//  the same snapshot to render without doing its own networking, and the watch
//  is handed the same bytes. The widget target compiles its own copy of
//  `WeatherWidgetSnapshot` / `WeatherSnapshotStore` (WeatherWidget/
//  WidgetSnapshot.swift) and the watch another (HazeWatch/WatchSnapshot.swift);
//  every field name below is shared with both, so keep the three in step.
//
//  The snapshot is more than one reading. It carries the forecast hours ahead
//  as display-ready readings, so a widget or a complication can follow the
//  clock between fetches by exactly the rule the app's own hero follows
//  (`WeatherBundle.currentReading(at:)`): the fetched reading while it is
//  fresh, then the forecast hour nearest the moment. An hour after the app
//  was last opened, the widget, the watch and Siri all say what the page
//  would say, instead of the number it said when it was fetched.
//

import Foundation
#if os(iOS)
import WidgetKit
#endif

/// One forecast hour, pre-formatted so the widget stays purely presentational.
struct WeatherWidgetHour: Codable, Hashable {
    let time: String      // "11AM"
    let symbol: String    // SF Symbol name
    let temp: String      // "78°"
    /// Spoken with the hour, so the glyph needn't be. Optional so snapshots
    /// written before it decode.
    var conditionText: String? = nil
}

/// One forecast day for the large widget's outlook list.
struct WeatherWidgetDay: Codable, Hashable {
    let name: String      // "Today", "Tue"
    let symbol: String    // SF Symbol name
    let low: String       // "67°"
    let high: String      // "88°"
    var conditionText: String? = nil
    /// Local midnight of the day in the place's timezone, so an outlook read
    /// after midnight can start from the new today. Optional for old records.
    var date: Date? = nil
}

/// One forecast hour as it reads when it stands for "now": everything the
/// widget's headline shows, for the moment `date` is the nearest hour.
struct WeatherWidgetReading: Codable, Hashable {
    let date: Date
    let time: String
    let symbol: String
    let temp: String
    let conditionText: String
    /// The high and low of the day this hour falls on, in the place's timezone.
    let highText: String
    let lowText: String
    let skyHexes: [UInt]
    let accentHex: UInt

    var hour: WeatherWidgetHour {
        WeatherWidgetHour(time: time, symbol: symbol, temp: temp, conditionText: conditionText)
    }
}

/// Everything the widget needs to draw, baked into display-ready values.
struct WeatherWidgetSnapshot: Codable, Hashable {
    let locationName: String
    let temperatureText: String   // "81°"
    let conditionSymbol: String
    let conditionText: String     // "Partly Cloudy"
    let highLowText: String       // "H:88°  L:67°"
    let highText: String          // "88°"
    let lowText: String           // "67°"
    let skyHexes: [UInt]          // sky gradient stops (top → bottom)
    let accentHex: UInt
    let aqiText: String?          // "Air quality alert" / "Air quality · Good"
    let aqiAlert: Bool
    let hours: [WeatherWidgetHour]
    /// Optional so snapshots cached before this field existed still decode.
    let days: [WeatherWidgetDay]?
    /// When the forecast behind these numbers was fetched (the bundle's
    /// `fetchedAt`), which is what the "now" rule counts from.
    let updatedAt: Date
    // Optional (and `var`) so records from before these fields decode, and so
    // an older reader simply ignores them.
    /// The hours ahead, from an hour before the fetch, for `resolved(at:)`.
    var readings: [WeatherWidgetReading]? = nil
    /// The Open-Meteo unit the numbers are in ("fahrenheit" | "celsius"), so a
    /// reader can tell a record in the wrong units from a current one.
    var temperatureUnit: String? = nil
    /// The place's timezone identifier, for anything that prints a time.
    var timezone: String? = nil
    /// The place's id ("lat,lon", as `Place.id`).
    var placeID: String? = nil
    /// "classic" or "weatherNext": the model behind the numbers.
    var source: String? = nil

    /// Shown in the widget gallery / before any real data has been written.
    static let placeholder = WeatherWidgetSnapshot(
        locationName: "Fairfax",
        temperatureText: "81°",
        conditionSymbol: "cloud.sun.fill",
        conditionText: "Partly Cloudy",
        highLowText: "H:88°  L:67°",
        highText: "88°",
        lowText: "67°",
        skyHexes: [0x3A6FB0, 0x5E92C8, 0x9DBBD6],
        accentHex: 0xFFD66B,
        aqiText: "Air quality alert",
        aqiAlert: true,
        hours: [
            .init(time: "11AM", symbol: "sun.max.fill", temp: "81°"),
            .init(time: "12PM", symbol: "cloud.sun.fill", temp: "83°"),
            .init(time: "1PM", symbol: "cloud.sun.fill", temp: "84°"),
            .init(time: "2PM", symbol: "cloud.fill", temp: "84°"),
            .init(time: "3PM", symbol: "cloud.sun.fill", temp: "83°"),
            .init(time: "4PM", symbol: "sun.max.fill", temp: "82°")
        ],
        days: [
            .init(name: "Today", symbol: "cloud.sun.fill", low: "67°", high: "88°"),
            .init(name: "Tue", symbol: "sun.max.fill", low: "70°", high: "90°"),
            .init(name: "Wed", symbol: "cloud.bolt.rain.fill", low: "68°", high: "84°"),
            .init(name: "Thu", symbol: "cloud.rain.fill", low: "65°", high: "79°"),
            .init(name: "Fri", symbol: "cloud.sun.fill", low: "66°", high: "83°")
        ],
        updatedAt: .now)
}

// MARK: - "Now", by the app's rule

extension WeatherWidgetSnapshot {
    /// Mirrors `WeatherBundle.currentFreshness`: how long the fetched reading
    /// stands as "now" before the hourly series takes over.
    static let currentFreshness: TimeInterval = 45 * 60

    /// The reading for `now` by the rule the app's own hero follows
    /// (`WeatherBundle.currentReading(at:)`, mirrored here line for line):
    /// the fetched reading while it is fresh, then the forecast hour nearest
    /// the clock, provided one lies within ninety minutes. Nil means the
    /// fetched reading still stands.
    func reading(at now: Date) -> WeatherWidgetReading? {
        guard now.timeIntervalSince(updatedAt) > Self.currentFreshness,
              let readings,
              let nearest = readings.min(by: {
                  abs($0.date.timeIntervalSince(now)) < abs($1.date.timeIntervalSince(now))
              }),
              abs(nearest.date.timeIntervalSince(now)) < 90 * 60 else { return nil }
        return nearest
    }

    /// The snapshot as it reads at `now`: the headline by the rule above, the
    /// hourly strip from the hour in progress (the app's `upcomingHours`), and
    /// the outlook from today.
    func resolved(at now: Date) -> WeatherWidgetSnapshot {
        var strip = hours
        if let readings, !readings.isEmpty {
            let start = readings.firstIndex { $0.date >= now.addingTimeInterval(-3600) } ?? 0
            strip = readings[start...].prefix(6).map(\.hour)
        }
        let r = reading(at: now)
        return WeatherWidgetSnapshot(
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

    /// The outlook without the days that have already ended, the first of
    /// what remains being today.
    private static func outlook(_ days: [WeatherWidgetDay], at now: Date) -> [WeatherWidgetDay] {
        var remaining: [WeatherWidgetDay] = []
        for (i, day) in days.enumerated() {
            let end = i + 1 < days.count ? days[i + 1].date : day.date?.addingTimeInterval(24 * 3600)
            if let end, end <= now { continue }
            remaining.append(day)
        }
        guard remaining.count < days.count, let first = remaining.first else { return days }
        remaining[0] = WeatherWidgetDay(name: "Today", symbol: first.symbol, low: first.low,
                                        high: first.high, conditionText: first.conditionText,
                                        date: first.date)
        return remaining
    }
}

/// The location + unit preferences the widget needs to fetch on its own. Mirrors
/// the widget's copy in `WidgetWeather.swift` — keep the two in sync.
struct WidgetLocation: Codable {
    let latitude: Double
    let longitude: Double
    let name: String
    let timezone: String
    let temperatureUnit: String
    let windSpeedUnit: String
    let precipitationUnit: String
    /// Decides whether the NBM overlay applies, exactly as `NBMOverlay.covers`
    /// decides it for the app. Optional for records written before it.
    var countryCode: String? = nil
}

/// The saved-places mirror for the widget's city picker. Matches the widget's
/// copy in `WeatherWidget/WidgetPlaceIntent.swift` — keep the two in sync.
struct WidgetSavedPlace: Codable {
    let id: String
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double
    var countryCode: String? = nil
}

/// Reads/writes the snapshot in the shared App Group container.
///
/// Every write reports whether it changed anything, which is what decides
/// whether the widgets reload and the watch is sent anything: a load followed
/// by its extras publishes twice, and the app refreshes every few minutes, so
/// reloading unconditionally spent WidgetKit's budget on identical faces.
enum WeatherSnapshotStore {
    static let appGroup = "group.com.aniketh.Weather"
    static let widgetKind = "WeatherWidget"
    private static let key = "weather_widget_snapshot_v1"
    private static let locationKey = "weather_widget_location_v1"
    private static let unitPrefsKey = "weather_widget_unit_prefs_v1"
    private static let savedPlacesKey = "weather_widget_saved_places_v1"
    private static let knownPlacesKey = "weather_widget_known_places_v1"

    /// The App Group on the iPhone and iPad, where the widget and the watch
    /// bridge read. The Mac has neither, and no group entitlement either, so
    /// there the one record anything reads (Siri's snapshot) stays in the
    /// app's own defaults, and the rest is not written at all.
    private static var defaults: UserDefaults? {
        #if os(iOS)
        UserDefaults(suiteName: appGroup)
        #else
        UserDefaults.standard
        #endif
    }

    /// Stores `data` under `key`; true when it differs from what was there.
    @discardableResult
    private static func store(_ data: Data, forKey key: String) -> Bool {
        guard let defaults, defaults.data(forKey: key) != data else { return false }
        defaults.set(data, forKey: key)
        return true
    }

    /// True when what a widget would draw changed. The fetch stamp alone does
    /// not count: the app refreshes every few minutes and mostly lands on the
    /// same rounded numbers, and a widget that next reloads on its own reads
    /// the newer stamp from here regardless.
    @discardableResult
    static func write(_ snapshot: WeatherWidgetSnapshot) -> Bool {
        write(snapshot, forKey: key)
    }

    static func read() -> WeatherWidgetSnapshot? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WeatherWidgetSnapshot.self, from: data)
    }

    private static func write(_ snapshot: WeatherWidgetSnapshot, forKey key: String) -> Bool {
        guard let defaults, let data = try? JSONEncoder().encode(snapshot) else { return false }
        let old = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(WeatherWidgetSnapshot.self, from: $0) }
        guard store(data, forKey: key) else { return false }
        return old.map { $0.restamped(snapshot.updatedAt) != snapshot } ?? true
    }

    @discardableResult
    static func writeLocation(_ location: WidgetLocation) -> Bool {
        #if os(iOS)
        guard let data = try? JSONEncoder().encode(location) else { return false }
        return store(data, forKey: locationKey)
        #else
        return false
        #endif
    }

    /// The place the device-following widgets were last pointed at.
    static func readLocation() -> WidgetLocation? {
        #if os(iOS)
        guard let data = defaults?.data(forKey: locationKey) else { return nil }
        return try? JSONDecoder().decode(WidgetLocation.self, from: data)
        #else
        return nil
        #endif
    }

    /// Units-only record for pinned widgets, written on *every* load — the
    /// full location record only follows the device place, so a saved-cities-
    /// only user would otherwise never share their units. The clock style
    /// rides along, so a widget's or the watch's own fetch labels its hours
    /// the way the app does. Matches the widget's copy in
    /// `WeatherWidget/WidgetWeather.swift` and the watch's reader.
    @discardableResult
    static func writeUnitPrefs(temperatureUnit: String,
                               windSpeedUnit: String,
                               precipitationUnit: String) -> Bool {
        #if os(iOS)
        struct Prefs: Codable {
            let temperatureUnit: String
            let windSpeedUnit: String
            let precipitationUnit: String
            let timeFormat: String
        }
        let prefs = Prefs(temperatureUnit: temperatureUnit,
                          windSpeedUnit: windSpeedUnit,
                          precipitationUnit: precipitationUnit,
                          timeFormat: Fmt.timeFormat.rawValue)
        guard let data = try? JSONEncoder().encode(prefs) else { return false }
        return store(data, forKey: unitPrefsKey)
        #else
        return false
        #endif
    }

    /// Mirrors the saved-places list so pinned widgets can offer them. Every
    /// place ever offered is also kept in a short archive, so a widget pinned
    /// to a city that has since been removed from the list keeps its name and
    /// its country (and so its forecast model) instead of falling back to
    /// the device location.
    static func writeSavedPlaces(_ places: [Place]) {
        #if os(iOS)
        let mirrored = places.map {
            WidgetSavedPlace(id: $0.id, name: $0.name, subtitle: $0.subtitle,
                             latitude: $0.latitude, longitude: $0.longitude,
                             countryCode: $0.countryCode)
        }
        guard let defaults, let data = try? JSONEncoder().encode(mirrored) else { return }
        defaults.set(data, forKey: savedPlacesKey)

        let known = defaults.data(forKey: knownPlacesKey)
            .flatMap { try? JSONDecoder().decode([WidgetSavedPlace].self, from: $0) } ?? []
        let ids = Set(mirrored.map(\.id))
        let archive = Array((mirrored + known.filter { !ids.contains($0.id) }).prefix(60))
        if let archived = try? JSONEncoder().encode(archive) {
            defaults.set(archived, forKey: knownPlacesKey)
        }
        #endif
    }

    // MARK: Per-place snapshots (pinned widgets)

    /// The pinned widget's cache key, mirrored from the widget's own
    /// `WidgetPlaceIntent.swift`: the unit is part of it, so a unit change is
    /// a miss rather than a stale number in the wrong scale.
    private static func snapshotKey(forPlaceID id: String, unit: String) -> String {
        "weather_widget_snapshot_v1_place_\(id)_\(unit)"
    }

    /// A saved city's page, filed where a widget pinned to it looks first, so
    /// the pinned widget shows the page's own numbers.
    @discardableResult
    static func write(_ snapshot: WeatherWidgetSnapshot, forPlaceID id: String, unit: String) -> Bool {
        #if os(iOS)
        return write(snapshot, forKey: snapshotKey(forPlaceID: id, unit: unit))
        #else
        return false
        #endif
    }
}

extension WeatherWidgetSnapshot {
    /// The same snapshot under a different fetch stamp, for comparing what
    /// two records would draw.
    func restamped(_ date: Date) -> WeatherWidgetSnapshot {
        WeatherWidgetSnapshot(
            locationName: locationName, temperatureText: temperatureText,
            conditionSymbol: conditionSymbol, conditionText: conditionText,
            highLowText: highLowText, highText: highText, lowText: lowText,
            skyHexes: skyHexes, accentHex: accentHex, aqiText: aqiText, aqiAlert: aqiAlert,
            hours: hours, days: days, updatedAt: date, readings: readings,
            temperatureUnit: temperatureUnit, timezone: timezone, placeID: placeID,
            source: source)
    }
}

// MARK: - Building a snapshot from live data (app side only)

extension WeatherWidgetSnapshot {
    /// How far past the fetch the readings run: beyond the twelve hours the
    /// watch will show a record for, with room for a full hourly strip at
    /// the end of them.
    private static let readingsAhead: TimeInterval = 18 * 3600

    /// Bake a display-ready snapshot from a freshly loaded bundle, file it
    /// where the widgets and the watch read, and reload only what changed.
    ///
    /// `followsDevice` is the view model's gate: the device-following widgets
    /// (and the watch) take this bundle only when it is the device's place,
    /// or when location is unavailable and the page is all there is.
    /// `pinnable` files it for any widget pinned to this place, which is how
    /// a pinned widget comes to show the page's numbers, station report and
    /// all, rather than a cruder fetch of its own. The units go out on every
    /// call either way.
    static func publish(from bundle: WeatherBundle,
                        temperatureUnit: TemperatureUnit,
                        speedUnit: SpeedUnit,
                        precipUnit: PrecipUnit = .auto,
                        followsDevice: Bool = true,
                        pinnable: Bool = false) {
        let unit = temperatureUnit.apiValue
        let precip = precipUnit.apiValue(temperatureUnit: temperatureUnit)
        var widgetsChanged = false
        var watchChanged = false

        if WeatherSnapshotStore.writeUnitPrefs(temperatureUnit: unit,
                                               windSpeedUnit: speedUnit.apiValue,
                                               precipitationUnit: precip) {
            // A pinned widget keys its cache by unit, so this alone sends it
            // back for numbers in the new scale.
            widgetsChanged = true
            watchChanged = true
        }

        let snapshot = make(from: bundle, temperatureUnit: temperatureUnit)
        if pinnable,
           WeatherSnapshotStore.write(snapshot, forPlaceID: bundle.place.id, unit: unit) {
            widgetsChanged = true
        }

        if followsDevice {
            let stampBefore = WeatherSnapshotStore.read()?.updatedAt
            if WeatherSnapshotStore.write(snapshot) { widgetsChanged = true }
            // The watch shows "Updated" from the stamp and times its own fetch
            // from it, so a newer stamp is worth sending even when the face
            // would not change.
            if WeatherSnapshotStore.read()?.updatedAt != stampBefore { watchChanged = true }
            if WeatherSnapshotStore.writeLocation(WidgetLocation(
                latitude: bundle.place.latitude,
                longitude: bundle.place.longitude,
                name: bundle.place.name,
                timezone: bundle.timezone.identifier,
                temperatureUnit: unit,
                windSpeedUnit: speedUnit.apiValue,
                precipitationUnit: precip,
                countryCode: bundle.place.countryCode)) {
                watchChanged = true
            }
        }

        #if os(iOS)
        if widgetsChanged {
            WidgetCenter.shared.reloadTimelines(ofKind: WeatherSnapshotStore.widgetKind)
        }
        // The watch has its own App Group; it gets the same records by hand.
        if watchChanged { WatchBridge.shared.publish() }
        #endif
    }

    /// `temperatureUnit` is the unit the bundle was fetched in, stamped on
    /// the record so readers can tell a stale unit from a current one.
    static func make(from bundle: WeatherBundle,
                     temperatureUnit: TemperatureUnit? = nil,
                     now: Date = Date()) -> WeatherWidgetSnapshot {
        let tz = bundle.timezone
        // The page's own "now" at the moment of publishing: the fetched
        // reading (station report included) while it is fresh, which it
        // always is straight after a load.
        let current = bundle.currentReading(at: now)
        let condition = current.condition
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz

        let hours = bundle.upcomingHours.prefix(6).map { h in
            WeatherWidgetHour(time: Fmt.hour(h.date, timezone: tz),
                              symbol: h.condition.symbolName,
                              temp: Fmt.tempDegree(h.temperature),
                              conditionText: h.condition.description)
        }

        // The hero's range: today's, falling back to the reading itself.
        let high = Fmt.tempDegree(bundle.today?.tempMax ?? current.temperature)
        let low = Fmt.tempDegree(bundle.today?.tempMin ?? current.temperature)
        let highLow = bundle.today == nil ? "" : "H:\(high)  L:\(low)"

        let days = bundle.daily.prefix(6).enumerated().map { i, d in
            WeatherWidgetDay(name: i == 0 ? "Today" : Fmt.weekday(d.date, timezone: tz),
                             symbol: d.condition.symbolName,
                             low: Fmt.tempDegree(d.tempMin),
                             high: Fmt.tempDegree(d.tempMax),
                             conditionText: d.condition.description,
                             date: d.date)
        }

        // Use the exact same time-of-day + condition gradient the app shows, so the
        // widget matches the background at dawn/day/dusk/night.
        let phase = DayPhase.current(now: current.date,
                                     sunrise: bundle.today?.sunrise,
                                     sunset: bundle.today?.sunset,
                                     isDay: condition.isDay)
        let skyHexes = SkyPalette.gradientHexes(phase: phase, kind: condition.kind)

        // Each hour as the hero would show it once it is the nearest one:
        // `CurrentWeather.advanced(to:)` takes the hour's temperature, code
        // and day flag, which are exactly what is baked here. The range is
        // the day the hour falls on, so a reading past midnight carries the
        // new day's high and low.
        let windowStart = bundle.fetchedAt.addingTimeInterval(-3600)
        let windowEnd = bundle.fetchedAt.addingTimeInterval(readingsAhead)
        let readings = bundle.hourly
            .filter { $0.date >= windowStart && $0.date <= windowEnd }
            .map { h -> WeatherWidgetReading in
                let day = bundle.daily.first { cal.isDate($0.date, inSameDayAs: h.date) } ?? bundle.today
                let hourPhase = DayPhase.current(now: h.date, sunrise: day?.sunrise,
                                                 sunset: day?.sunset, isDay: h.isDay)
                return WeatherWidgetReading(
                    date: h.date,
                    time: Fmt.hour(h.date, timezone: tz),
                    symbol: h.condition.symbolName,
                    temp: Fmt.tempDegree(h.temperature),
                    conditionText: h.condition.description,
                    highText: Fmt.tempDegree(day?.tempMax ?? h.temperature),
                    lowText: Fmt.tempDegree(day?.tempMin ?? h.temperature),
                    skyHexes: SkyPalette.gradientHexes(phase: hourPhase, kind: h.condition.kind),
                    accentHex: h.condition.accentHex)
            }

        let aqiText: String?
        let aqiAlert: Bool
        if let aq = bundle.airQuality {
            if aq.usAQI > 100 {
                aqiText = "Air quality alert"
                aqiAlert = true
            } else {
                aqiText = "Air quality · \(aq.category.short)"
                aqiAlert = false
            }
        } else {
            aqiText = nil
            aqiAlert = false
        }

        return WeatherWidgetSnapshot(
            locationName: bundle.place.name,
            temperatureText: Fmt.tempDegree(current.temperature),
            conditionSymbol: condition.symbolName,
            conditionText: condition.description,
            highLowText: highLow,
            highText: high,
            lowText: low,
            skyHexes: skyHexes,
            accentHex: condition.accentHex,
            aqiText: aqiText,
            aqiAlert: aqiAlert,
            hours: Array(hours),
            days: Array(days),
            updatedAt: bundle.fetchedAt,
            readings: readings,
            temperatureUnit: (temperatureUnit ?? Fmt.temperatureUnit).apiValue,
            timezone: tz.identifier,
            placeID: bundle.place.id,
            source: (bundle.source ?? .classic).rawValue)
    }
}

/// Bridges the app's `Color`-based palette into plain hex values for the snapshot.
private extension WeatherCondition {
    var accentHex: UInt {
        if isStormy { return 0xC9B6FF }
        if isSnowy { return 0xCFE5FF }
        switch kind {
        case .clear, .mainlyClear:                     return isDay ? 0xFFD66B : 0xBFD3FF
        case .rain, .drizzle, .showers, .freezingRain: return 0x8FD0FF
        default:                                       return isDay ? 0xEAF2FF : 0xBFD3FF
        }
    }
}
