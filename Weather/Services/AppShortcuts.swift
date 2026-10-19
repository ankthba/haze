//
//  AppShortcuts.swift
//  Weather
//
//  Siri / Shortcuts / Spotlight entry points. The check-weather intent answers
//  from the published snapshot — display-ready strings, no network, so Siri
//  replies instantly even offline. It reads "now" by the same rule as the
//  widgets and the app's own hero, and says how old the forecast is once
//  that matters.
//

import AppIntents
import Foundation

struct CheckWeatherIntent: AppIntent {
    static let title: LocalizedStringResource = "Check the Weather"
    static let description = IntentDescription(
        "Speaks the current conditions from Haze's latest forecast.")

    /// Past this the answer says when the forecast is from.
    private static let datedAge: TimeInterval = 60 * 60
    /// Past this it is too old to read out as today's weather at all.
    private static let maxAge: TimeInterval = 12 * 60 * 60

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let voice = Voice.current
        let defaults = UserDefaults.standard
        // An intent can run in a launch that never builds the view model, so
        // the clock style the times are printed in is read the way it does.
        Fmt.timeFormat = TimeFormat(rawValue: defaults.string(forKey: "time_format") ?? "") ?? .system
        let unit = (TemperatureUnit(rawValue: defaults.string(forKey: "temp_unit") ?? "") ?? .fahrenheit).apiValue

        let now = Date()
        guard let stored = WeatherSnapshotStore.read(),
              stored.temperatureUnit.map({ $0 == unit }) ?? true else {
            return .result(dialog: "\(voice.pick("Open Haze once to load a forecast first.", whimsy: "Open Haze once so it can fetch the sky for you."))")
        }
        let age = now.timeIntervalSince(stored.updatedAt)
        let timezone = stored.timezone.flatMap(TimeZone.init(identifier:)) ?? .current
        guard age < Self.maxAge else {
            let when = Fmt.time(stored.updatedAt, timezone: timezone)
            return .result(dialog: "\(voice.pick("Haze's last forecast for \(stored.locationName) is from \(when), too long ago to trust. Open Haze to bring it up to date.", whimsy: "Haze's last look at \(stored.locationName) was at \(when), and the sky has moved on since. Open Haze to catch up."))")
        }

        // The same reading the widget is showing right now.
        let snapshot = stored.resolved(at: now)
        let condition = snapshot.conditionText == "—" ? nil : snapshot.conditionText.lowercased()
        let conditions = condition.map { "\(snapshot.temperatureText) and \($0)" } ?? snapshot.temperatureText

        var line: String
        if age < Self.datedAge {
            line = voice.pick("It's \(conditions) in \(snapshot.locationName).",
                              whimsy: "\(snapshot.locationName) is sitting at \(conditions).")
        } else {
            let when = Fmt.time(stored.updatedAt, timezone: timezone)
            line = voice.pick("As of \(when), Haze expected \(conditions) in \(snapshot.locationName) around now.",
                              whimsy: "As of \(when), Haze was expecting \(snapshot.locationName) to be \(conditions) about now.")
        }
        if !snapshot.highLowText.isEmpty {
            line += " " + voice.pick("Today runs \(snapshot.lowText) to \(snapshot.highText).",
                                     whimsy: "Today wanders between \(snapshot.lowText) and \(snapshot.highText).")
        }
        return .result(dialog: "\(line)")
    }
}

struct OpenRadarIntent: AppIntent {
    static let title: LocalizedStringResource = "Open the Radar"
    static let description = IntentDescription("Opens Haze straight to the precipitation radar.")
    static let openAppWhenRun = true

    /// The app can't be deep-linked synchronously from here; leave a note the
    /// root view acts on the moment the scene is active.
    @MainActor
    func perform() async throws -> some IntentResult {
        UserDefaults.standard.set(true, forKey: Self.pendingKey)
        return .result()
    }

    static let pendingKey = "pending_open_radar"
}

struct HazeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CheckWeatherIntent(),
            phrases: [
                "Check the weather in \(.applicationName)",
                "What's the weather in \(.applicationName)",
            ],
            shortTitle: "Check Weather",
            systemImageName: "cloud.sun")
        AppShortcut(
            intent: OpenRadarIntent(),
            phrases: [
                "Open the radar in \(.applicationName)",
                "Show me the \(.applicationName) radar",
            ],
            shortTitle: "Radar",
            systemImageName: "dot.radiowaves.left.and.right")
    }
}
