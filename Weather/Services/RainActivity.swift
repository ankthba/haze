//
//  RainActivity.swift
//  Weather
//
//  Live Activity for an imminent rain window: started while the app is open
//  and rain is due within the nowcast horizon at the device's own place,
//  updated on each refresh (and by the background check), ended when the
//  window passes.
//
//  The app owns every string and colour in the activity — it has the timezone,
//  the user's clock format and the sky palette; the widget only draws. The
//  attributes struct is mirrored in `WeatherWidget/RainLiveActivity.swift` —
//  keep the two byte-identical, ActivityKit matches them by name and coding.
//
//  Nothing on the Lock Screen counts down. A Live Activity is only redrawn
//  when the app updates it, so "Rain in 25 minutes" was still saying 25
//  minutes half an hour later; every time here is a clock time, which stays
//  true for as long as it is on screen.
//

#if os(iOS)

import Foundation
import ActivityKit

nonisolated struct RainActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Short and human: "Rain around 3:40", "Rain easing by 5:10".
        let headline: String
        /// One quiet supporting line, or empty.
        let detail: String
        /// One value per 15-minute step for the next three hours, normalised
        /// 0…1 — the shape of the shower.
        let intensities: [Double]
        /// Four labels spread across that window ("3:15", "4PM", "5PM", "6PM"),
        /// formatted in the place's own timezone and the user's clock style.
        let axisLabels: [String]
        /// Where in the window the rain starts, 0…1, for the marker line.
        let startFraction: Double?
        /// The app's own sky gradient for this place and hour.
        let skyHexes: [UInt]
        /// Used only for the compact Dynamic Island slot.
        let beginsAt: Date?
        /// What the headline becomes once the state has gone stale (the
        /// window it describes is over and nothing has updated it since).
        /// Optional so a state from before the field decodes.
        var staleHeadline: String? = nil
    }
    let placeName: String
}

@MainActor
enum RainActivityManager {
    private static var activity: Activity<RainActivityAttributes>?
    /// The place the tracked activity was started for — its placeName is
    /// frozen in the attributes, so state from any other place must never
    /// touch it (a browsed city's rain under the home city's name).
    private static var activityPlaceID: String?

    /// Which place each running activity belongs to, by activity id. The
    /// activity outlives the process, and after a relaunch this is the only
    /// way to tell the home city's survivor from a stray.
    private static let ownersKey = "rain_activity_owners_v1"

    private static var owners: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: ownersKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: ownersKey) }
    }

    /// The place Live Activities belong to: the device's own. A browsed
    /// city's rain is the page's business, not the Lock Screen's.
    private static var home: Place? { LocationManager.rememberedDevicePlace() }

    static func sync(nowcast: RainNowcast?, bundle: WeatherBundle, usesInches: Bool) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        #if DEBUG
        // The demo reel keeps the Dynamic Island clear.
        if DemoStage.isOn { return }
        #endif
        let placeID = bundle.place.id
        adoptSurvivor(for: placeID)

        // The device has moved on to another place: the old home's shower is
        // no longer the reader's.
        if activity != nil, let home, activityPlaceID != home.id {
            end()
        }
        // A bundle for a different (browsed) place neither updates nor ends
        // the home activity, and never starts one of its own.
        if activity != nil, activityPlaceID != placeID { return }
        if activity == nil, placeID != home?.id { return }

        guard let nowcast else {
            end()
            return
        }

        let phase = SunEstimate(now: bundle.current.date,
                                     sunrise: bundle.today?.sunrise,
                                     sunset: bundle.today?.sunset,
                                     isDay: bundle.current.isDay)
        let sky = SkyPalette.gradientHexes(sun: phase, kind: bundle.current.condition.kind)
        let content = makeContent(for: nowcast, minutely: bundle.minutely ?? [],
                                  timezone: bundle.timezone, skyHexes: sky, usesInches: usesInches)

        if let activity {
            Task { await activity.update(content) }
            return
        }

        // Only *start* for a window with a moment worth waiting for.
        guard content.state.startFraction != nil || content.state.beginsAt != nil else { return }
        activity = try? Activity.request(
            attributes: RainActivityAttributes(placeName: bundle.place.name),
            content: content)
        activityPlaceID = activity != nil ? placeID : nil
        if let activity { owners[activity.id] = placeID }
    }

    /// From the background check, which has a fresh nowcast (always in
    /// millimetres) but no bundle: re-times the home activity, or ends it
    /// once the rain is over. Never starts one; that needs the app on screen.
    static func refreshInBackground(minutely: [MinutePoint], place: Place) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        adoptSurvivor(for: place.id)
        guard let current = activity, activityPlaceID == place.id else { return }
        guard let nowcast = RainNowcast.compute(minutely: minutely, wetThreshold: 0.12) else {
            end()
            return
        }
        let timezone = place.timezone.flatMap(TimeZone.init(identifier:)) ?? .current
        let content = makeContent(for: nowcast, minutely: minutely, timezone: timezone,
                                  skyHexes: current.content.state.skyHexes, usesInches: false)
        Task { await current.update(content) }
    }

    static func end() {
        guard let current = activity else { return }
        activity = nil
        activityPlaceID = nil
        owners[current.id] = nil
        Task { await current.end(nil, dismissalPolicy: .immediate) }
    }

    /// Live Activities outlive the process: after a relaunch the static is
    /// nil while the old activity may still sit on the Lock Screen. The home
    /// place's survivor is adopted (instead of requesting a duplicate that
    /// could never be ended), but only by the home place: the first city to
    /// sync after a launch used to take it over whatever it was. Strays from
    /// other places, and duplicates, are ended.
    private static func adoptSurvivor(for placeID: String) {
        guard activity == nil else { return }
        let survivors = Activity<RainActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
        let recorded = self.owners
        // Forget activities that are gone.
        let live = Set(Activity<RainActivityAttributes>.activities.map(\.id))
        var owners = recorded.filter { live.contains($0.key) }
        defer { if owners != recorded { self.owners = owners } }
        guard !survivors.isEmpty, let home else { return }

        // One started before owners were recorded is the home city's when
        // it carries the home city's name.
        func owner(of survivor: Activity<RainActivityAttributes>) -> String? {
            owners[survivor.id] ?? (survivor.attributes.placeName == home.name ? home.id : nil)
        }
        if placeID == home.id, let mine = survivors.first(where: { owner(of: $0) == home.id }) {
            activity = mine
            activityPlaceID = home.id
            owners[mine.id] = home.id
        }
        var keptOne = activity != nil
        for survivor in survivors where survivor.id != activity?.id {
            if owner(of: survivor) == home.id, !keptOne {
                // Home's, waiting for the home page to sync.
                keptOne = true
                continue
            }
            owners[survivor.id] = nil
            Task { await survivor.end(nil, dismissalPolicy: .immediate) }
        }
    }

    // MARK: - Composing the state

    private static func makeContent(for nowcast: RainNowcast,
                                    minutely: [MinutePoint],
                                    timezone tz: TimeZone,
                                    skyHexes: [UInt],
                                    usesInches: Bool) -> ActivityContent<RainActivityAttributes.ContentState> {
        let now = Date()
        let voice = Voice.current
        let step: TimeInterval = 15 * 60

        let steps = minutely
            .filter { $0.date.addingTimeInterval(step) > now }
            .prefix(12)
        // Normalised against steady rain rather than the window's own peak, so
        // a drizzle reads as a drizzle instead of being stretched to full
        // height. (Steady ≈ 2.5 mm/h — 0.6 mm per 15-minute step.)
        let steady = usesInches ? 0.025 : 0.6
        let intensities = steps.map { min($0.precipitation / steady, 1) }
        let windowEnd = (steps.last?.date ?? now).addingTimeInterval(step)
        let issued = Fmt.time(now, timezone: tz)

        let begins: Date?
        let headline: String
        let staleHeadline: String
        // When the state stops being true: the end of the rain, where the
        // nowcast sees one, otherwise the end of the window it covers.
        let staleAt: Date
        switch nowcast.phase {
        case .starting(let start):
            let at = Fmt.time(start, timezone: tz)
            begins = start
            headline = voice.pick("Rain around \(at)", whimsy: "Rain due around \(at)")
            staleHeadline = voice.pick("Rain outlook from \(issued)", whimsy: "Rain outlook as of \(issued)")
            staleAt = windowEnd
        case .startingAndEnding(let start, let end):
            let from = Fmt.time(start, timezone: tz)
            let to = Fmt.time(end, timezone: tz)
            begins = start
            headline = voice.pick("Rain \(from) to \(to)", whimsy: "Rain dropping by \(from) to \(to)")
            staleHeadline = voice.pick("Rain should have passed by \(to)",
                                       whimsy: "The rain ought to have moved on by \(to)")
            staleAt = end
        case .easing(let end):
            let to = Fmt.time(end, timezone: tz)
            begins = nil
            headline = voice.pick("Rain easing by \(to)", whimsy: "Rain letting up by \(to)")
            staleHeadline = voice.pick("Rain should have eased by \(to)",
                                       whimsy: "The rain ought to have let up by \(to)")
            staleAt = end
        case .persisting:
            begins = nil
            headline = voice.pick("Rain for the next few hours", whimsy: "Rain settling in for a few hours")
            staleHeadline = voice.pick("Rain outlook from \(issued)", whimsy: "Rain outlook as of \(issued)")
            staleAt = windowEnd
        }

        // Where the rain lands inside the three-hour window, so the drawing can
        // mark it in the right place instead of guessing.
        let startFraction: Double? = begins.flatMap { start in
            guard let first = steps.first?.date else { return nil }
            let span: TimeInterval = 3 * 3600
            let offset = start.timeIntervalSince(first)
            return offset >= 0 && offset <= span ? offset / span : nil
        }

        // A quiet second line: when it's worst, if there's a clear peak.
        var detail = ""
        if let peak = steps.max(by: { $0.precipitation < $1.precipitation }),
           peak.precipitation > steady * 0.75 {
            let at = Fmt.time(peak.date, timezone: tz)
            detail = voice.pick("Heaviest near \(at)", whimsy: "At its heaviest near \(at)")
        }

        let state = RainActivityAttributes.ContentState(
            headline: headline,
            detail: detail,
            intensities: Array(intensities),
            axisLabels: axisLabels(from: steps.first?.date ?? now, timezone: tz),
            startFraction: startFraction,
            skyHexes: skyHexes,
            beginsAt: begins,
            staleHeadline: staleHeadline)
        return ActivityContent(state: state, staleDate: max(staleAt, now.addingTimeInterval(step)))
    }

    /// The window's first mark is its own clock time rather than "Now", which
    /// stopped being true the moment the activity went unrefreshed.
    private static func axisLabels(from start: Date, timezone: TimeZone) -> [String] {
        [Fmt.clockTime(start, timezone: timezone)] + (1...3).map { hour in
            Fmt.hour(start.addingTimeInterval(Double(hour) * 3600), timezone: timezone)
        }
    }
}

#endif
