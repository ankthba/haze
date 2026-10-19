//
//  RainAlertsService.swift
//  Weather
//
//  Background awareness: while the app is closed, a periodic BGAppRefresh
//  check fetches one cheap nowcast (+ NWS alerts) for the remembered device
//  place and posts a local notification when rain is about to start or a new
//  advisory lands. Each rain window and each alert id notifies once.
//
//  iOS decides when (and whether) background refreshes actually run: this is
//  best-effort by platform design, not a guaranteed schedule. The Mac has no
//  BGTaskScheduler at all; there the app runs the same check on its own
//  refresh timer for as long as it's open.
//

import Foundation
#if os(iOS)
import BackgroundTasks
#endif
import UserNotifications
import CoreLocation

@MainActor
enum RainAlertsService {
    static let taskIdentifier = "com.aniketh.Weather.refresh"

    private static let enabledKey = "notifications_enabled"
    private static let notifiedRainKey = "notified_rain_window_v1"
    private static let notifiedAlertsKey = "notified_alert_ids_v1"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    // MARK: - Lifecycle

    #if os(iOS)
    /// Must run before the app finishes launching. The handler runs on the
    /// main queue: the closure is main-actor isolated (so is everything it
    /// calls), and with `using: nil` the system ran it on a background queue
    /// of its own, a main-actor closure off the main thread.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier,
                                        using: .main) { task in
            guard let refresh = task as? BGAppRefreshTask else { return }
            handle(refresh)
        }
    }
    #else
    static func register() {}
    #endif

    /// Asks for notification permission; reports whether it was granted.
    static func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        // Deliberately NOT asking for `.timeSensitive`: that option is
        // deprecated (iOS 15 replaced it with the Time Sensitive
        // Notifications entitlement), and that entitlement is one this App ID
        // does not carry — see the note in Weather.entitlements, which keeps
        // unregistered capabilities out of the build on purpose. Asking for
        // it here requested a capability the app has no right to.
        //
        // The interruption levels set elsewhere are still correct: they take
        // effect the moment the capability is enabled, and until then the
        // system quietly serves them as ordinary notifications.
        let granted = (try? await center.requestAuthorization(
            options: [.alert, .sound])) ?? false
        return granted
    }

    #if os(iOS)
    /// Queue the next background check. Called when the app backgrounds and
    /// after each background run. Queued whether or not alerts are on: the
    /// same run keeps the widgets and the watch current.
    static func scheduleNextCheck() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 20 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func cancelScheduledChecks() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
    }

    // MARK: - The background check

    private static func handle(_ task: BGAppRefreshTask) {
        scheduleNextCheck()
        let work = Task {
            await runCheck()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }
    #else
    static func scheduleNextCheck() {}
    static func cancelScheduledChecks() {}
    #endif

    /// One cheap fetch for the device place; fires at most one rain and one
    /// alert notification per run.
    static func runCheck() async {
        // The background allowance: a place resolved up to a week ago still
        // stands, so the checks keep running for someone who has not opened
        // the app today (see LocationManager.backgroundMaxAge).
        guard let place = LocationManager.rememberedDevicePlace(maxAge: LocationManager.backgroundMaxAge)
        else { return }
        #if os(macOS)
        // The Mac has no widgets or Live Activities to keep current, so with
        // alerts off there is nothing here for it to do.
        guard isEnabled else { return }
        #endif

        // Exactly two requests: the minimal nowcast and the alerts feed, not
        // the full extras fetch, whose AQI + station chain would be discarded.
        async let minutelyFetch = fetchMinutely(place: place)
        async let alertsFetch = WeatherService().fetchAlerts(place: place)
        let minutely = await minutelyFetch
        let alerts = await alertsFetch

        if isEnabled, let minutely {
            await notifyRainIfNeeded(minutely: minutely, place: place)
        }
        if isEnabled, let alerts {
            await notifyAlertsIfNeeded(alerts, place: place)
        }

        // Rebuild the scheduled digest / golden-hour from the freshest cached
        // forecast, so an overnight background run keeps tomorrow's digest
        // current. (Raw-string unit keys mirror WeatherViewModel's storage.)
        // The source follows the view model's effectiveSource rule: WeatherNext
        // only counts once a key exists, otherwise the cache holds Open-Meteo.
        let d = UserDefaults.standard
        let chosen = ForecastSource(rawValue: d.string(forKey: WeatherViewModel.forecastSourceKey) ?? "")
            ?? .classic
        let units = WeatherCache.Units(
            temperature: TemperatureUnit(rawValue: d.string(forKey: "temp_unit") ?? "") ?? .fahrenheit,
            speed: SpeedUnit(rawValue: d.string(forKey: "speed_unit") ?? "") ?? .mph,
            precip: PrecipUnit(rawValue: d.string(forKey: "precip_unit") ?? "") ?? .auto,
            source: .effective(for: chosen))
        // A background launch never constructs the view model, so the shared
        // formatter settings are still at their process defaults, and the
        // notification copy reads them: the clock style in every time it
        // quotes (a 24-hour user was sent "7:30 PM"), the precipitation unit
        // in the snow total's label. Restored from the same keys the view
        // model stores them under.
        Fmt.temperatureUnit = units.temperature
        Fmt.precipUnit = units.precip
        Fmt.timeFormat = TimeFormat(rawValue: d.string(forKey: "time_format") ?? "") ?? .system
        Fmt.pressureUnit = PressureUnit(rawValue: d.string(forKey: "pressure_unit") ?? "") ?? .hPa

        // The widgets and the watch, before the planner: a fresh page lands
        // in the cache here, and the planner below then reads it.
        await WidgetBackgroundRefresh.run(place: place, minutely: minutely, alerts: alerts)

        if let cached = await WeatherCache.shared.bundle(for: place, units: units) {
            NotificationPlanner.refresh(bundle: cached,
                                        usesFahrenheit: units.temperature == .fahrenheit)
        }
    }

    // MARK: Rain

    private static func notifyRainIfNeeded(minutely: [MinutePoint], place: Place) async {
        // Fixed mm threshold: this fetch always requests millimetres.
        guard let nowcast = RainNowcast.compute(minutely: minutely, wetThreshold: 0.12),
              case .starting(let start) = leadPhase(nowcast.phase),
              start.timeIntervalSinceNow > 0,
              start.timeIntervalSinceNow < 45 * 60 else { return }

        // One notification per rain window: windows within 30 min of the last
        // notified one count as the same shower.
        let last = UserDefaults.standard.double(forKey: notifiedRainKey)
        guard abs(start.timeIntervalSince1970 - last) > 30 * 60 else { return }
        UserDefaults.standard.set(start.timeIntervalSince1970, forKey: notifiedRainKey)

        let timezone = place.timezone.flatMap(TimeZone.init(identifier:)) ?? .current
        let voice = Voice.current
        let at = Fmt.time(start, timezone: timezone)
        let content = NotificationPlanner.content(
            title: voice.pick("Rain on the way", whimsy: "Rain's about to turn up"),
            body: voice.pick(
                "Starting around \(at) near \(place.name).",
                whimsy: "It arrives around \(at) near \(place.name), so take an umbrella."),
            thread: .rain,
            timeSensitive: true,
            relevance: 0.8)
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "rain-\(Int(start.timeIntervalSince1970))",
                                  content: content, trigger: nil))
    }

    /// Collapses the phases to "does rain begin, and when".
    private static func leadPhase(_ phase: RainNowcast.Phase) -> RainNowcast.Phase {
        switch phase {
        case .startingAndEnding(let start, _): .starting(start)
        default: phase
        }
    }

    // MARK: Alerts

    private static func notifyAlertsIfNeeded(_ alerts: [WeatherAlert], place: Place) async {
        let stored = UserDefaults.standard.stringArray(forKey: notifiedAlertsKey) ?? []
        let announced = Set(stored.map(alertKey))
        // An alert the NWS updates or extends comes back under a new id, with
        // the earlier messages listed in its references. Deduped by id alone,
        // every update re-announced the same warning, sometimes several times
        // a storm. So an alert counts as announced when its own id or any id
        // it references was, and it joins the set itself, which carries the
        // chain through the next update too.
        func wasAnnounced(_ alert: WeatherAlert) -> Bool {
            announced.contains(alertKey(alert.id))
                || (alert.references ?? []).contains { announced.contains(alertKey($0)) }
        }
        // Pruned to what's still in force: expired ids fall out naturally,
        // active ones stay deduped, and the set is bounded by the number of
        // concurrent alerts. (A hard cap-and-wipe re-notified everything mid-
        // storm, exactly when duplicates are most annoying.)
        var notified = Set(alerts.filter(wasAnnounced).map { alertKey($0.id) })

        guard let fresh = alerts.first(where: { !wasAnnounced($0) && $0.isUrgent })
            ?? alerts.first(where: { !wasAnnounced($0) }) else {
            UserDefaults.standard.set(Array(notified), forKey: notifiedAlertsKey)
            return
        }
        notified.insert(alertKey(fresh.id))
        UserDefaults.standard.set(Array(notified), forKey: notifiedAlertsKey)

        // Advisories are the one place the whimsical voice never reaches: a
        // severe-weather headline is not the place for a softer register.
        // Critical sound needs an Apple-approved entitlement we don't have, so
        // it would be silently downgraded. Time-sensitive is the honest tier.
        let content = NotificationPlanner.content(
            title: fresh.event,
            body: fresh.headline ?? "Active advisory for \(place.name). Open Haze for details.",
            thread: .advisory,
            timeSensitive: fresh.isUrgent,
            relevance: fresh.isUrgent ? 1.0 : 0.75)
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "alert-\(fresh.id)",
                                  content: content, trigger: nil))
    }

    /// One spelling per alert. A feature id is the alert's URL
    /// ("https://api.weather.gov/alerts/urn:oid:..."), a reference may be
    /// that URL or the bare "urn:oid:..." identifier, and ids stored before
    /// references were read are URLs; the last path component is the same
    /// identifier in all three.
    nonisolated static func alertKey(_ id: String) -> String {
        id.split(separator: "/").last.map(String.init) ?? id
    }

    // MARK: Minimal nowcast fetch

    /// The smallest possible Open-Meteo request: 15-minute precipitation only,
    /// always in millimetres so the wet threshold is unit-stable.
    private static func fetchMinutely(place: Place) async -> [MinutePoint]? {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            .init(name: "latitude", value: String(place.latitude)),
            .init(name: "longitude", value: String(place.longitude)),
            .init(name: "minutely_15", value: "precipitation"),
            .init(name: "forecast_minutely_15", value: "12"),
            .init(name: "precipitation_unit", value: "mm"),
            .init(name: "timezone", value: "auto"),
        ]
        guard let url = components?.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { return nil }

        struct Response: Decodable {
            struct M: Decodable { let time: [String]; let precipitation: [Double?] }
            let minutely_15: M?
            let timezone: String
            let utc_offset_seconds: Int
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let m = decoded.minutely_15 else { return nil }

        // Stamps at Open-Meteo's one reported offset, each the end of its
        // step: the same reading as the forecast's own nowcast.
        let tz = TimeZone(identifier: decoded.timezone)
            ?? TimeZone(secondsFromGMT: decoded.utc_offset_seconds) ?? .current
        let parser = LocalTimeParser(timezone: tz, wireOffsetSeconds: decoded.utc_offset_seconds)
        return WeatherService.minutePoints(times: m.time, amounts: m.precipitation, parser: parser)
    }
}
