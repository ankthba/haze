//
//  WidgetBackgroundRefresh.swift
//  Weather
//
//  The background check's share of keeping the Home Screen and the wrist
//  current: when iOS wakes the app for its periodic refresh, the widgets and
//  the watch get a new snapshot without anyone opening the app, and a rain
//  Live Activity is re-timed (or ended, once the rain is over).
//
//  It costs the Classic page's own two requests (the forecast and its NBM
//  overlay) and only when the record the widgets hold is going stale, which
//  the widgets' own fetches often see to first. It never spends Google
//  WeatherNext quota: with that source chosen, the page's last Google
//  forecast is re-filed instead, and the widgets step along its hours.
//
//  Called from `RainAlertsService.runCheck` with what that check already
//  fetched. The Mac has no widgets and no background task, so there this
//  does nothing.
//

import Foundation

@MainActor
enum WidgetBackgroundRefresh {
    /// Younger than this, the record on file is left alone: the app or a
    /// widget fetched it moments ago, and another fetch would only repeat it.
    private static let fetchAge: TimeInterval = 30 * 60

    static func run(place: Place, minutely: [MinutePoint]?, alerts: [WeatherAlert]?) async {
        #if os(iOS)
        if let minutely { RainActivityManager.refreshInBackground(minutely: minutely, place: place) }

        let d = UserDefaults.standard
        let temperatureUnit = TemperatureUnit(rawValue: d.string(forKey: "temp_unit") ?? "") ?? .fahrenheit
        let speedUnit = SpeedUnit(rawValue: d.string(forKey: "speed_unit") ?? "") ?? .mph
        let precipUnit = PrecipUnit(rawValue: d.string(forKey: "precip_unit") ?? "") ?? .auto
        let chosen = ForecastSource(rawValue: d.string(forKey: WeatherViewModel.forecastSourceKey) ?? "")
            ?? .classic
        let units = WeatherCache.Units(temperature: temperatureUnit, speed: speedUnit,
                                       precip: precipUnit, source: .effective(for: chosen))
        // A background launch never builds the view model, so the formatter
        // settings the snapshot is printed with are restored here, from the
        // keys it stores them under.
        Fmt.temperatureUnit = temperatureUnit
        Fmt.precipUnit = precipUnit
        Fmt.timeFormat = TimeFormat(rawValue: d.string(forKey: "time_format") ?? "") ?? .system

        // The widgets follow the place they were last pointed at; with
        // location off that may be a viewed city rather than the device.
        let target: Place
        let isDevicePlace: Bool
        if let record = WeatherSnapshotStore.readLocation(), record.placeID != place.id {
            target = Place(name: record.name, admin1: nil, country: nil,
                           countryCode: record.countryCode,
                           latitude: record.latitude, longitude: record.longitude,
                           timezone: record.timezone)
            isDevicePlace = false
        } else {
            target = place
            isDevicePlace = true
        }

        let stored = WeatherSnapshotStore.read().flatMap {
            $0.placeID == target.id && $0.temperatureUnit == temperatureUnit.apiValue ? $0 : nil
        }
        if let stored, Date().timeIntervalSince(stored.updatedAt) < fetchAge { return }

        let previous = await WeatherCache.shared.bundle(for: target, units: units)
        let bundle: WeatherBundle
        if units.source == .classic {
            guard let fetched = try? await WeatherService().fetchForecast(
                for: target, temperatureUnit: temperatureUnit, speedUnit: speedUnit,
                precipUnit: precipUnit, source: .classic) else { return }
            // The alerts this check just fetched, and the page's last air
            // quality, so the reading filed here is no poorer than the page's.
            // There is no station report: that chain is three more requests,
            // and the app adds one the moment it is opened.
            bundle = fetched.applying(airQuality: previous?.airQuality, observation: nil,
                                      observedCode: nil, alerts: alerts ?? previous?.alerts,
                                      temperatureUnit: temperatureUnit, speedUnit: speedUnit)
            // The app's next launch opens on these numbers too, so the page
            // and the widget it was last seen beside agree from the first frame.
            if isDevicePlace {
                await WeatherCache.shared.save(bundle, units: units)
            }
        } else {
            // Only ever forward: a widget's own fetch since then is newer.
            guard let previous,
                  previous.fetchedAt > (stored?.updatedAt ?? .distantPast) else { return }
            bundle = previous
        }

        WeatherWidgetSnapshot.publish(from: bundle,
                                      temperatureUnit: temperatureUnit,
                                      speedUnit: speedUnit,
                                      precipUnit: precipUnit,
                                      followsDevice: true)
        #endif
    }
}

#if os(iOS)
private extension WidgetLocation {
    /// `Place.id`'s formula, so the record can be matched to its place.
    var placeID: String {
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return "\(r(latitude)),\(r(longitude))"
    }
}
#endif
