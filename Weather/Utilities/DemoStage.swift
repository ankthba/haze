//
//  DemoStage.swift
//  Weather
//
//  Debug builds only, and only under the `-hazeTour` launch argument: stages
//  the weather the demo reel needs where the real sky will not oblige at the
//  hour of the recording (an evening thunderstorm over São Paulo, a clear
//  sunset in San Francisco). The current reading, the next hours, the nowcast
//  and today's row are all rewritten together so the page agrees with itself.
//

#if DEBUG
import Foundation

enum DemoStage {
    static let isOn = ProcessInfo.processInfo.arguments.contains("-hazeTour")

    /// The staged bundle, or nil when this one is not for staging (or is
    /// staged already).
    /// `-hazeStage <scene>`: one settled scene for a store screenshot, on
    /// whichever place is showing. Everything on the page is rewritten
    /// together (the reading, the hours, the nowcast, today's row, and the
    /// temperatures if the scene needs colder or milder air), so nothing on
    /// it disagrees with the sky. `-hazeStageTemp 27` is the reading wanted,
    /// in the page's own unit.
    static let scene: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let i = arguments.firstIndex(of: "-hazeStage"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }()
    /// When the page now showing was staged, so it is not staged twice.
    private static var stagedAt: Date?

    static func staged(_ bundle: WeatherBundle) -> WeatherBundle? {
        if let scene {
            if let stagedAt, bundle.fetchedAt == stagedAt { return nil }
            let staged = scenery(bundle, scene)
            stagedAt = staged?.fetchedAt
            return staged
        }
        guard isOn else { return nil }
        switch bundle.place.name {
        case "São Paulo": return bundle.current.code == 95 ? nil : storm(bundle)
        case "San Francisco": return bundle.current.code == 1 ? nil : fair(bundle)
        default: return nil
        }
    }

    private struct Scene {
        var code: Int
        var cloud: Double
        /// Low, mid and high cloud for the hours ahead.
        var layers: (Double, Double, Double)
        var humidity: Double
        /// Per hour from now: code, chance, millimetres.
        var hours: [(Int, Double, Double)]
        /// What follows the script.
        var after: (Int, Double)
        /// Millimetres per quarter hour from now.
        var minutes: [Double]
        var dayCode: Int
        var dayChance: Double
        var daySum: Double
        var snow: Double? = nil
    }

    private static let scenes: [String: Scene] = [
        "partly": Scene(code: 2, cloud: 58, layers: (56, 28, 4), humidity: 52,
                        hours: [(2, 0, 0), (2, 0, 0), (1, 0, 0), (2, 0, 0), (1, 0, 0), (1, 0, 0)],
                        after: (1, 0), minutes: [], dayCode: 2, dayChance: 5, daySum: 0),
        "clear": Scene(code: 1, cloud: 16, layers: (0, 6, 18), humidity: 48,
                       hours: [(1, 0, 0), (0, 0, 0), (0, 0, 0), (1, 0, 0)],
                       after: (0, 0), minutes: [], dayCode: 1, dayChance: 0, daySum: 0),
        "rain": Scene(code: 63, cloud: 100, layers: (95, 100, 80), humidity: 91,
                      hours: [(63, 94, 2.8), (63, 90, 2.4), (61, 82, 1.2), (61, 70, 0.8), (80, 45, 0.4), (3, 25, 0)],
                      after: (3, 12), minutes: [0.7, 0.8, 0.7, 0.6, 0.6, 0.5, 0.5, 0.4, 0.3, 0.3, 0.2, 0.2],
                      dayCode: 63, dayChance: 94, daySum: 14),
        "snow": Scene(code: 73, cloud: 100, layers: (100, 100, 70), humidity: 88,
                      hours: [(73, 92, 1.4), (73, 90, 1.3), (73, 84, 1.0), (71, 70, 0.6), (71, 52, 0.3), (3, 24, 0)],
                      after: (3, 10), minutes: [0.35, 0.35, 0.3, 0.3, 0.3, 0.25, 0.25, 0.2, 0.2, 0.15, 0.15, 0.1],
                      dayCode: 73, dayChance: 92, daySum: 9, snow: 9),
        "storm": Scene(code: 95, cloud: 100, layers: (100, 100, 100), humidity: 93,
                       hours: [(95, 96, 7.2), (95, 88, 4.6), (63, 60, 1.5), (3, 24, 0)],
                       after: (2, 8), minutes: [2.1, 2.4, 1.9, 1.5, 0.9, 0.4, 0, 0, 0, 0, 0, 0],
                       dayCode: 95, dayChance: 96, daySum: 18),
    ]

    private static func scenery(_ bundle: WeatherBundle, _ name: String) -> WeatherBundle? {
        guard let scene = scenes[name], var root = open(bundle) else { return nil }
        let now = Date().timeIntervalSinceReferenceDate
        let imperial = (root["temperatureUnit"] as? String) == "fahrenheit"
        let mm: (Double) -> Double = { imperial ? $0 / 25.4 : $0 }

        // Colder or milder air, moved everywhere at once.
        var shift = 0.0
        let arguments = ProcessInfo.processInfo.arguments
        if let i = arguments.firstIndex(of: "-hazeStageTemp"), i + 1 < arguments.count,
           let wanted = Double(arguments[i + 1]),
           let reading = (root["current"] as? [String: Any])?["temperature"] as? Double {
            shift = wanted - reading
        }
        func moved(_ row: inout [String: Any], _ keys: [String]) {
            for key in keys { if let value = row[key] as? Double { row[key] = value + shift } }
        }

        if var current = root["current"] as? [String: Any] {
            current["date"] = now
            current["code"] = scene.code
            current["precipitation"] = mm(scene.hours.first?.2 ?? 0)
            current["cloudCover"] = scene.cloud
            current["humidity"] = scene.humidity
            moved(&current, ["temperature", "apparentTemperature", "dewPoint"])
            root["current"] = current
        }
        root["fetchedAt"] = now
        if var hours = root["hourly"] as? [[String: Any]] {
            for i in hours.indices {
                moved(&hours[i], ["temperature", "apparentTemperature", "dewPoint"])
                guard let date = hours[i]["date"] as? Double else { continue }
                let step = Int(((date - now) / 3600).rounded(.up))
                guard step >= 0, step < 16 else { continue }
                let (code, chance, amount) = scene.hours.indices.contains(step)
                    ? scene.hours[step] : (scene.after.0, scene.after.1, 0)
                hours[i]["code"] = code
                hours[i]["precipitationProbability"] = chance
                hours[i]["precipitation"] = mm(amount)
                hours[i]["humidity"] = scene.humidity
                hours[i]["cloudCoverLow"] = scene.layers.0
                hours[i]["cloudCoverMid"] = scene.layers.1
                hours[i]["cloudCoverHigh"] = scene.layers.2
            }
            root["hourly"] = hours
        }
        let quarter = 900.0
        let first = (now / quarter).rounded(.down) * quarter
        root["minutely"] = scene.minutes.enumerated().map { i, amount in
            ["date": first + Double(i) * quarter, "precipitation": mm(amount)]
        }
        if var days = root["daily"] as? [[String: Any]] {
            for i in days.indices { moved(&days[i], ["tempMax", "tempMin", "apparentMax", "apparentMin"]) }
            if let today = days.lastIndex(where: { ($0["date"] as? Double ?? .infinity) <= now }) {
                // The reading has to sit inside today's own range.
                if let reading = (root["current"] as? [String: Any])?["temperature"] as? Double {
                    if let high = days[today]["tempMax"] as? Double, high < reading + 1 { days[today]["tempMax"] = reading + 1 }
                    if let low = days[today]["tempMin"] as? Double, low > reading - 2 { days[today]["tempMin"] = reading - 2 }
                }
                days[today]["code"] = scene.dayCode
                days[today]["precipitationProbabilityMax"] = scene.dayChance
                days[today]["precipitationSum"] = mm(scene.daySum)
                if let snow = scene.snow { days[today]["snowfallSum"] = imperial ? snow / 2.54 : snow }
            }
            root["daily"] = days
        }
        if var yesterday = root["yesterday"] as? [String: Any] {
            moved(&yesterday, ["high", "low", "sameHourTemperature"])
            root["yesterday"] = yesterday
        }
        // A station's report would write the real sky back over the hero.
        root["observation"] = nil
        root["alerts"] = [[String: Any]]()
        return close(root)
    }

    private static func open(_ bundle: WeatherBundle) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(bundle) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func close(_ root: [String: Any]) -> WeatherBundle? {
        guard let out = try? JSONSerialization.data(withJSONObject: root) else { return nil }
        return try? JSONDecoder().decode(WeatherBundle.self, from: out)
    }

    /// A mostly clear evening, dry for the rest of the day.
    private static func fair(_ bundle: WeatherBundle) -> WeatherBundle? {
        guard var root = open(bundle) else { return nil }
        let now = Date().timeIntervalSinceReferenceDate
        if var current = root["current"] as? [String: Any] {
            current["date"] = now
            current["code"] = 1
            current["precipitation"] = 0
            current["cloudCover"] = 14
            current["humidity"] = 58
            root["current"] = current
        }
        root["fetchedAt"] = now
        if var hours = root["hourly"] as? [[String: Any]] {
            for i in hours.indices {
                guard let date = hours[i]["date"] as? Double,
                      date > now - 3600, date < now + 12 * 3600 else { continue }
                hours[i]["code"] = date < now + 5 * 3600 ? 1 : 0
                hours[i]["precipitationProbability"] = 0
                hours[i]["precipitation"] = 0
                hours[i]["cloudCoverLow"] = 0
                hours[i]["cloudCoverMid"] = 6
                hours[i]["cloudCoverHigh"] = 14
            }
            root["hourly"] = hours
        }
        root["minutely"] = [[String: Any]]()
        root["alerts"] = [[String: Any]]()
        if var days = root["daily"] as? [[String: Any]],
           let today = days.lastIndex(where: { ($0["date"] as? Double ?? .infinity) <= now }) {
            days[today]["code"] = 1
            days[today]["precipitationProbabilityMax"] = 0
            days[today]["precipitationSum"] = 0
            root["daily"] = days
        }
        return close(root)
    }

    /// A thunderstorm at its height, gone inside two hours.
    private static func storm(_ bundle: WeatherBundle) -> WeatherBundle? {
        guard var root = open(bundle) else { return nil }

        let now = Date().timeIntervalSinceReferenceDate
        let inches = (root["temperatureUnit"] as? String) == "fahrenheit"
        let mm: (Double) -> Double = { inches ? $0 / 25.4 : $0 }

        if var current = root["current"] as? [String: Any] {
            current["date"] = now
            current["code"] = 95
            current["isDay"] = false
            current["precipitation"] = mm(6.5)
            current["cloudCover"] = 100
            current["humidity"] = 93
            current["windGust"] = (current["windSpeed"] as? Double ?? 8) * 2.6 + 14
            root["current"] = current
        }
        root["fetchedAt"] = now

        if var hours = root["hourly"] as? [[String: Any]] {
            // The storm at its height now, gone inside two hours.
            let script: [(code: Int, chance: Double, amount: Double)] =
                [(95, 96, 7.2), (95, 88, 4.6), (3, 24, 0), (2, 14, 0)]
            for i in hours.indices {
                guard let date = hours[i]["date"] as? Double else { continue }
                let step = Int(((date - now) / 3600).rounded(.up))
                if step >= script.count, step < 14 {
                    // Dry and breaking up behind it.
                    hours[i]["code"] = 2
                    hours[i]["precipitationProbability"] = 8
                    hours[i]["precipitation"] = 0
                    continue
                }
                guard script.indices.contains(step) else { continue }
                hours[i]["code"] = script[step].code
                hours[i]["precipitationProbability"] = script[step].chance
                hours[i]["precipitation"] = mm(script[step].amount)
                hours[i]["humidity"] = 93
                hours[i]["cloudCoverLow"] = 100
                hours[i]["cloudCoverMid"] = 100
            }
            root["hourly"] = hours
        }

        // Heavy for the next hour and a half, then dry: "easing around…".
        let quarter = 900.0
        let first = (now / quarter).rounded(.down) * quarter
        let amounts: [Double] = [2.1, 2.4, 1.9, 1.5, 0.9, 0.4, 0, 0, 0, 0, 0, 0]
        root["minutely"] = amounts.enumerated().map { i, amount in
            ["date": first + Double(i) * quarter, "precipitation": mm(amount)]
        }

        if var days = root["daily"] as? [[String: Any]],
           let today = days.lastIndex(where: { ($0["date"] as? Double ?? .infinity) <= now }) {
            days[today]["code"] = 95
            days[today]["precipitationProbabilityMax"] = 96
            days[today]["precipitationSum"] = mm(18)
            root["daily"] = days
        }

        return close(root)
    }
}
#endif
