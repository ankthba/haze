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
    static func staged(_ bundle: WeatherBundle) -> WeatherBundle? {
        guard isOn else { return nil }
        switch bundle.place.name {
        case "São Paulo": return bundle.current.code == 95 ? nil : storm(bundle)
        case "San Francisco": return bundle.current.code == 1 ? nil : fair(bundle)
        default: return nil
        }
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
