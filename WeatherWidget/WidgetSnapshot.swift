//
//  WidgetSnapshot.swift
//  WeatherWidget
//
//  The widget's own copy of the shared snapshot read from the App Group. Must
//  stay byte-compatible (Codable keys, App Group id, key) with the app's
//  `Weather/Services/WidgetSharing.swift`, and its "now" rule must stay the
//  app's own: `resolved(at:)` below mirrors `WeatherBundle.currentReading(at:)`
//  so that every entry of the timeline says what the app's hero would say at
//  that moment.
//

import Foundation
import SwiftUI

nonisolated struct WeatherWidgetHour: Codable, Hashable {
    let time: String
    let symbol: String
    let temp: String
    var conditionText: String? = nil
}

nonisolated struct WeatherWidgetDay: Codable, Hashable {
    let name: String
    let symbol: String
    let low: String
    let high: String
    var conditionText: String? = nil
    var date: Date? = nil
}

/// One forecast hour as it reads when it stands for "now".
nonisolated struct WeatherWidgetReading: Codable, Hashable {
    let date: Date
    let time: String
    let symbol: String
    let temp: String
    let conditionText: String
    let highText: String
    let lowText: String
    let skyHexes: [UInt]
    let accentHex: UInt

    var hour: WeatherWidgetHour {
        WeatherWidgetHour(time: time, symbol: symbol, temp: temp, conditionText: conditionText)
    }
}

nonisolated struct WeatherWidgetSnapshot: Codable, Hashable {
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
    let hours: [WeatherWidgetHour]
    /// Optional so snapshots cached before this field existed still decode.
    let days: [WeatherWidgetDay]?
    let updatedAt: Date
    var readings: [WeatherWidgetReading]? = nil
    var temperatureUnit: String? = nil
    var timezone: String? = nil
    var placeID: String? = nil
    var source: String? = nil

    /// The widget gallery and Xcode previews only: a convincing sample that
    /// must never stand in for real data on someone's Home Screen.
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

    /// What a placed widget shows with nothing real to show: no reading has
    /// reached it yet, or the last one is in the wrong units or too old to
    /// pass for today. It says so plainly rather than inventing a city.
    static let empty = WeatherWidgetSnapshot(
        locationName: "Haze",
        temperatureText: "—°",
        conditionSymbol: "cloud.sun.fill",
        conditionText: "Open Haze",
        highLowText: "",
        highText: "—°",
        lowText: "—°",
        skyHexes: [0x3D86E6, 0x68A4E8, 0xBCD7F1],
        accentHex: 0xEAF2FF,
        aqiText: nil,
        aqiAlert: false,
        hours: [],
        days: [],
        updatedAt: .distantPast)

    var isEmpty: Bool { updatedAt == .distantPast }
}

// MARK: - "Now", by the app's rule

extension WeatherWidgetSnapshot {
    /// Mirrors `WeatherBundle.currentFreshness`.
    nonisolated static let currentFreshness: TimeInterval = 45 * 60
    /// Past this a record is too old to show as today's weather.
    nonisolated static let maxAge: TimeInterval = 12 * 60 * 60

    /// The reading for `now`, mirroring `WeatherBundle.currentReading(at:)`
    /// line for line: the fetched reading while it is fresh, then the
    /// forecast hour nearest the clock, provided one lies within ninety
    /// minutes. Nil means the fetched reading still stands.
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

    /// The moments after `now` at which `resolved(at:)` reads differently:
    /// the fetched reading giving way to the hours, each hour's nearest
    /// window closing on the half hour, the strip moving on at the top of
    /// each hour, and the outlook at midnight. Each is taken a millisecond
    /// past the boundary (every rule here is strict at its edge), so the
    /// entry reads the far side of it.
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
    func timeline(from now: Date, through end: Date) -> [(date: Date, snapshot: WeatherWidgetSnapshot)] {
        var entries = [(date: now, snapshot: resolved(at: now))]
        for date in changeDates(after: now, through: end) {
            let next = resolved(at: date)
            if next != entries[entries.count - 1].snapshot {
                entries.append((date: date, snapshot: next))
            }
        }
        return entries
    }

    // MARK: Freshness

    /// How old this record may grow before the widget fetches its own. For
    /// a Classic record, the app's own freshness: until then the page itself
    /// still shows these exact numbers (a station report included), and a
    /// fetch of our own could only disagree with it. Google's forecast can't
    /// be fetched from here, so a WeatherNext record is followed along its
    /// own hours for a while rather than swapped early for another model.
    var refetchAge: TimeInterval {
        source == "weatherNext" ? 3 * 3600 : Self.currentFreshness
    }

    func needsRefetch(at now: Date) -> Bool {
        now.timeIntervalSince(updatedAt) >= refetchAge
    }

    /// Recent enough, and in the units the app is set to now.
    func isUsable(at now: Date, unit: String) -> Bool {
        now.timeIntervalSince(updatedAt) < Self.maxAge && (temperatureUnit ?? unit) == unit
    }

    /// When the timeline should next be rebuilt: when this record falls due
    /// for a fetch of its own, but never sooner than half an hour out, which
    /// keeps a run of failed fetches to about two reloads an hour, well
    /// inside WidgetKit's daily budget.
    func nextReload(after now: Date) -> Date {
        max(updatedAt.addingTimeInterval(refetchAge), now.addingTimeInterval(30 * 60))
    }
}

nonisolated enum WeatherSnapshotStore {
    static let appGroup = "group.com.aniketh.Weather"
    static let widgetKind = "WeatherWidget"
    private static let key = "weather_widget_snapshot_v1"

    static func read() -> WeatherWidgetSnapshot? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WeatherWidgetSnapshot.self, from: data)
    }
}

// MARK: - Color hex helper (mirrors the app's)

extension Color {
    init(hex: UInt, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}
