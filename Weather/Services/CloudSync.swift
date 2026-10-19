//
//  CloudSync.swift
//  Weather
//
//  Saved places and the settings worth carrying, mirrored through iCloud's
//  key-value store so a new phone opens with your cities already in place.
//  Deliberately small: no forecasts, no caches, just the few kilobytes that
//  are genuinely *yours*.
//
//  The store is best-effort by design (it needs an iCloud account and a
//  network at some point); every read falls back to the local value.
//

import Foundation

@MainActor
enum CloudSync {
    private static let store = NSUbiquitousKeyValueStore.default

    /// True once the iCloud key-value capability is enabled on the App ID and
    /// the user is signed in. Until then every call here is a no-op, so the
    /// feature can ship dark and light up the moment the checkbox is ticked
    /// (an unregistered entitlement would fail the device build outright).
    static var isAvailable: Bool {
        FileManager.default.ubiquityIdentityToken != nil
    }

    /// Keys mirrored in both directions. Values stay in UserDefaults as the
    /// source of truth for the running app; iCloud is the courier. The
    /// WeatherNext API key override is deliberately absent: a pasted
    /// credential is not a preference worth carrying to other devices.
    static let placesKey = "saved_places_v1"
    static let mirroredSettings = [
        "temp_unit", "speed_unit", "precip_unit", "pressure_unit",
        "time_format", "text_size", "home_card_order",
        "show_trend_card", "show_radar_preview", "show_wind_compass",
        "show_sun_card", "show_daily_brief", "radar_autoplay",
        Voice.defaultsKey, WeatherViewModel.forecastSourceKey,
    ]

    /// The saved-place ids as of the last time this device and iCloud agreed.
    /// Local only, never mirrored: it is what lets a merge tell a city one
    /// side added from a city the other side deleted.
    private static let placesBaseKey = "saved_places_cloud_base_v1"

    /// The one store observer, and the handler it calls. Each root view
    /// starts sync from its own `.task`, and the iOS app swaps roots as the
    /// layout crosses between phone and wide, so `start` runs more than once
    /// a session; one observer per call ran every iCloud push through
    /// `pull()` and the view model several times over.
    private static var observer: NSObjectProtocol?
    private static var changeHandler: (@MainActor () -> Void)?

    /// Push local values up. Called after any change worth carrying.
    ///
    /// The places list is merged with what iCloud already holds rather than
    /// written over it: a city another device added since this one last
    /// synced stays, and comes down into this device's list on the way.
    static func push() {
        guard isAvailable else { return }
        let defaults = UserDefaults.standard
        if let localData = defaults.data(forKey: placesKey) {
            if let local = decodePlaces(localData) {
                let remote = store.data(forKey: placesKey).flatMap(decodePlaces)
                let merged = remote.map { mergePlaces(primary: local, secondary: $0, base: placesBase()) }
                    ?? local
                if let data = encodePlaces(merged) { store.set(data, forKey: placesKey) }
                recordPlacesBase(merged)
                if merged != local, let data = encodePlaces(merged) {
                    defaults.set(data, forKey: placesKey)
                    // After the edit that called this has finished, so the
                    // view model re-reads a list it is not in the middle of
                    // writing.
                    let handler = changeHandler
                    Task { @MainActor in handler?() }
                }
            } else {
                // Unreadable here (a newer app's format, say): carried as is
                // rather than merged or dropped.
                store.set(localData, forKey: placesKey)
            }
        }
        for key in mirroredSettings {
            if let value = defaults.object(forKey: key) {
                store.set(value, forKey: key)
            }
        }
        store.synchronize()
    }

    /// Pull remote values down when they're newer than what we have. Returns
    /// true when something actually changed locally, so the caller can reload.
    ///
    /// Places merge by id against the last list both sides agreed on, rather
    /// than the remote blob replacing the local one: a city added here and not
    /// yet pushed survives (and goes up), one deleted elsewhere goes, and one
    /// added elsewhere arrives. Settings are single values and simply follow
    /// the remote.
    @discardableResult
    static func pull() -> Bool {
        guard isAvailable else { return false }
        let defaults = UserDefaults.standard
        var changed = false

        if let remoteData = store.data(forKey: placesKey) {
            let localData = defaults.data(forKey: placesKey)
            if let remote = decodePlaces(remoteData) {
                let local = localData.flatMap(decodePlaces) ?? []
                let merged = mergePlaces(primary: remote, secondary: local, base: placesBase())
                if merged != local, let data = encodePlaces(merged) {
                    defaults.set(data, forKey: placesKey)
                    changed = true
                }
                if merged != remote, let data = encodePlaces(merged) {
                    store.set(data, forKey: placesKey)
                    store.synchronize()
                }
                recordPlacesBase(merged)
            } else if remoteData != localData {
                defaults.set(remoteData, forKey: placesKey)
                changed = true
            }
        }
        for key in mirroredSettings {
            guard let remote = store.object(forKey: key) else { continue }
            let local = defaults.object(forKey: key)
            // Compare as strings: these are all scalars/arrays of scalars, and
            // it avoids an isEqual dance across NSNumber/NSString/NSArray.
            if String(describing: remote) != String(describing: local as Any) {
                defaults.set(remote, forKey: key)
                changed = true
            }
        }
        return changed
    }

    /// Start listening for pushes from the user's other devices. `onChange`
    /// runs on the main actor after remote values have been merged locally,
    /// including once now if the launch pull changed anything: places pulled
    /// here used to land in UserDefaults only, the view model kept the list
    /// it had loaded, and the next local edit pushed that stale list over
    /// every other device's cities.
    ///
    /// Idempotent: the first call installs the observer; a later one only
    /// swaps in its handler, so a second root view never adds a second one.
    static func start(onChange: @escaping @MainActor () -> Void) {
        changeHandler = onChange
        guard isAvailable, observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: store, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if pull() { changeHandler?() }
            }
        }
        store.synchronize()
        if pull() { onChange() }
    }

    // MARK: - Places merge

    /// A three-way merge by place id. `primary` supplies the order and, for a
    /// place both lists hold, the version kept; `base` is the last list both
    /// sides agreed on. A place only one side holds is a deletion by the other
    /// side when `base` has it (dropped) and an addition by this side when it
    /// does not (kept, the other list's additions slotted in at their own
    /// positions). With no base yet, nothing counts as deleted: a first sync
    /// is a union, never a loss.
    nonisolated static func mergePlaces(primary: [Place], secondary: [Place], base: Set<String>?) -> [Place] {
        let agreed = base ?? []
        let primaryIDs = Set(primary.map(\.id))
        let secondaryIDs = Set(secondary.map(\.id))
        var merged = primary.filter { secondaryIDs.contains($0.id) || !agreed.contains($0.id) }
        for (index, place) in secondary.enumerated()
        where !primaryIDs.contains(place.id) && !agreed.contains(place.id) {
            merged.insert(place, at: min(index, merged.count))
        }
        var seen = Set<String>()
        return merged.filter { seen.insert($0.id).inserted }
    }

    private static func placesBase() -> Set<String>? {
        UserDefaults.standard.stringArray(forKey: placesBaseKey).map(Set.init)
    }

    private static func recordPlacesBase(_ places: [Place]) {
        UserDefaults.standard.set(places.map(\.id), forKey: placesBaseKey)
    }

    private static func decodePlaces(_ data: Data) -> [Place]? {
        try? JSONDecoder().decode([Place].self, from: data)
    }

    private static func encodePlaces(_ places: [Place]) -> Data? {
        try? JSONEncoder().encode(places)
    }
}
