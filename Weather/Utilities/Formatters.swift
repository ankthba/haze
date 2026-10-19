//
//  Formatters.swift
//  Weather
//
//  Display formatting that honors each location's own timezone.
//

import Foundation

/// User-selectable clock style; `.system` follows the device's locale setting.
nonisolated enum TimeFormat: String, CaseIterable {
    case system
    case twelveHour
    case twentyFourHour
}

/// Rain amounts: `.auto` follows the temperature unit (°F → inches, °C → mm).
nonisolated enum PrecipUnit: String, CaseIterable, Codable {
    case auto, inch, mm

    /// The Open-Meteo API value, given the current temperature unit.
    func apiValue(temperatureUnit: TemperatureUnit) -> String {
        switch self {
        case .auto: temperatureUnit == .fahrenheit ? "inch" : "mm"
        case .inch: "inch"
        case .mm:   "mm"
        }
    }
}

/// Barometric pressure display unit (data always arrives as hPa).
nonisolated enum PressureUnit: String, CaseIterable {
    case hPa, inHg

    var label: String {
        switch self {
        case .hPa: "hPa"
        case .inHg: "inHg"
        }
    }
}

enum Fmt {
    /// Set from Settings (persisted by the view model); formatters consult them.
    static var timeFormat: TimeFormat = .system
    /// Set alongside the others from the view model, for display code that
    /// needs the unit and has no bundle to ask. Models do not read it: a
    /// bundle records the unit it was fetched in.
    static var temperatureUnit: TemperatureUnit = .fahrenheit
    static var temperatureUnitIsFahrenheit: Bool { temperatureUnit == .fahrenheit }
    static var precipUnit: PrecipUnit = .auto
    static var pressureUnit: PressureUnit = .hPa

    // The helpers marked `nonisolated` are pure functions of their arguments,
    // so models and services off the main actor can format with them; the
    // rest read the settings above, which belong to the main actor.

    /// Rounded integer temperature, no degree symbol (the UI adds a styled one).
    nonisolated static func temp(_ value: Double) -> String {
        String(Int(value.rounded()))
    }

    nonisolated static func tempDegree(_ value: Double) -> String {
        "\(Int(value.rounded()))°"
    }

    nonisolated static func percent(_ value: Double) -> String {
        "\(Int(value.rounded()))%"
    }

    nonisolated static func speed(_ value: Double) -> String {
        String(Int(value.rounded()))
    }

    /// Data arrives as hPa; converted for display when the user prefers inHg.
    static func pressure(_ value: Double) -> String {
        switch pressureUnit {
        case .hPa:  String(format: "%.0f", value)
        case .inHg: String(format: "%.2f", value * 0.02953)
        }
    }

    /// Visibility arrives from the API in metres; shown as miles alongside °F,
    /// kilometres alongside °C.
    nonisolated static func visibility(_ meters: Double, unit: TemperatureUnit) -> String {
        if unit == .fahrenheit {
            let miles = meters / 1609.344
            return miles >= 10 ? "10+ mi" : String(format: "%.1f mi", miles)
        }
        let km = meters / 1000
        return km >= 16 ? "16+ km" : String(format: "%.1f km", km)
    }

    static func precip(_ value: Double, unit: TemperatureUnit) -> String {
        precipUnit.apiValue(temperatureUnit: unit) == "inch"
            ? String(format: "%.2f in", value)
            : String(format: "%.1f mm", value)
    }

    /// A snowfall total. Open-Meteo sends snowfall in the precipitation unit's
    /// family, not the temperature's: inches when rain is in inches, else
    /// centimetres. So the label follows the precipitation setting; read off
    /// the temperature unit it called centimetres inches (and the reverse)
    /// whenever the two settings were mixed.
    static func snowfall(_ value: Double, unit: TemperatureUnit) -> String {
        precipUnit.apiValue(temperatureUnit: unit) == "inch"
            ? String(format: "%.1f in", value)
            : String(format: "%.0f cm", value)
    }

    /// Building a `DateFormatter` costs far more than using one, and these are
    /// called per row of every hourly strip, daily list and chart — so each
    /// distinct (style, timezone, clock setting, locale) is built once and kept.
    private static var formatters: [String: DateFormatter] = [:]
    private static var calendars: [String: Calendar] = [:]

    /// The device's 24-Hour Time toggle changes `hourCycle` but *not* the
    /// locale identifier, and a built formatter never re-resolves it — so it's
    /// part of the key, and the whole cache also flushes on any locale-prefs
    /// change (calendar, first weekday, …) as a catch-all.
    private static let localeChangeObserver: Void = {
        NotificationCenter.default.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                formatters.removeAll()
                calendars.removeAll()
            }
        }
    }()

    private static func formatter(_ style: String,
                                  timezone: TimeZone,
                                  configure: (DateFormatter) -> Void) -> DateFormatter {
        _ = localeChangeObserver
        let locale = Locale.current
        let key = "\(style)|\(timezone.identifier)|\(timeFormat.rawValue)|\(locale.identifier)|\(locale.hourCycle)"
        if let cached = formatters[key] { return cached }
        let f = DateFormatter()
        f.timeZone = timezone
        f.locale = locale
        configure(f)
        formatters[key] = f
        return f
    }

    private static func calendar(_ timezone: TimeZone) -> Calendar {
        let key = "\(timezone.identifier)|\(Locale.current.identifier)"
        if let cached = calendars[key] { return cached }
        var cal = Calendar.current
        cal.timeZone = timezone
        calendars[key] = cal
        return cal
    }

    static func hour(_ date: Date, timezone: TimeZone) -> String {
        let f = formatter("hour", timezone: timezone) { f in
            switch timeFormat {
            // The template "ha" stays on a twelve-hour clock even where the
            // day runs to 24 (en_GB), so "System" asks the locale which it is.
            case .system:
                let hours = f.locale.hourCycle
                if hours == .oneToTwelve || hours == .zeroToEleven {
                    f.setLocalizedDateFormatFromTemplate("ha")
                } else {
                    f.dateFormat = "HH"
                }
            case .twelveHour:     f.dateFormat = "ha"
            case .twentyFourHour: f.dateFormat = "HH"
            }
        }
        return f.string(from: date).replacingOccurrences(of: " ", with: "")
    }

    static func time(_ date: Date, timezone: TimeZone) -> String {
        let f = formatter("time", timezone: timezone) { f in
            switch timeFormat {
            case .system:         f.timeStyle = .short
            case .twelveHour:     f.dateFormat = "h:mm a"
            case .twentyFourHour: f.dateFormat = "HH:mm"
            }
        }
        // The formatter puts a narrow no-break space before AM or PM, which
        // some of the serif's weights don't carry: the fallback glyph opens a
        // gap twice as wide as a word space. A plain no-break space reads the
        // same in every weight.
        return f.string(from: date).replacingOccurrences(of: "\u{202F}", with: "\u{00A0}")
    }

    /// The time without its AM or PM, for a place too narrow for it where
    /// the context (a sunrise, a sunset) already says which half of the day.
    static func clockTime(_ date: Date, timezone: TimeZone) -> String {
        let f = formatter("clockTime", timezone: timezone) { f in
            switch timeFormat {
            case .system:
                let hours = f.locale.hourCycle
                f.dateFormat = (hours == .oneToTwelve || hours == .zeroToEleven) ? "h:mm" : "HH:mm"
            case .twelveHour:     f.dateFormat = "h:mm"
            case .twentyFourHour: f.dateFormat = "HH:mm"
            }
        }
        return f.string(from: date)
    }

    static func weekday(_ date: Date, timezone: TimeZone) -> String {
        formatter("weekday", timezone: timezone) { $0.dateFormat = "EEE" }
            .string(from: date)
    }

    static func fullWeekday(_ date: Date, timezone: TimeZone) -> String {
        formatter("fullWeekday", timezone: timezone) { $0.dateFormat = "EEEE" }
            .string(from: date)
    }

    /// Masthead date line, e.g. "Thursday, June 4".
    static func longDate(_ date: Date, timezone: TimeZone) -> String {
        formatter("longDate", timezone: timezone) { $0.setLocalizedDateFormatFromTemplate("EEEEMMMMd") }
            .string(from: date)
    }

    static func isToday(_ date: Date, timezone: TimeZone) -> Bool {
        calendar(timezone).isDateInToday(date)
    }

    /// "Updated 3:42 PM" style stamp.
    static func updatedStamp(_ date: Date, timezone: TimeZone) -> String {
        "Updated \(time(date, timezone: timezone))"
    }

    nonisolated static func windDirectionLabel(_ degrees: Double) -> String {
        let dirs = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE",
                    "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
        let index = Int((degrees / 22.5).rounded()) % 16
        return dirs[(index + 16) % 16]
    }

    /// The index as people read it: a whole number, 0 to 11+.
    nonisolated static func uv(_ value: Double) -> String {
        String(Int(max(0, value).rounded()))
    }

    /// The WHO band for the index as displayed, so a 2.6 that prints as "3"
    /// reads "Moderate", not "Low".
    nonisolated static func uvLabel(_ value: Double) -> String {
        switch max(0, value).rounded() {
        case ..<3: return "Low"
        case 3..<6: return "Moderate"
        case 6..<8: return "High"
        case 8..<11: return "Very High"
        default: return "Extreme"
        }
    }
}
