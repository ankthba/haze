//
//  WatchBridge.swift
//  HazeWatch
//
//  The watch's end of the phone's `WatchBridge`: the phone's App Group is on
//  the phone, so it sends the widgets' records across and they're filed here,
//  in the watch's own group, under the same keys. The app and the
//  complications then read them exactly as if the phone had written them in
//  place. A snapshot the watch fetched for itself since is only replaced by a
//  newer one, or by one for a different place or in different units.
//

import Foundation
import WatchConnectivity
import WidgetKit

/// Nonisolated: WatchConnectivity calls its delegate on a queue of its own.
nonisolated final class WatchReceiver: NSObject, @unchecked Sendable {
    static let shared = WatchReceiver()
    /// Posted on the main queue after new records are filed.
    static let didReceive = Notification.Name("HazeWatchReceivedRecords")

    private static let snapshotKey = "weather_widget_snapshot_v1"
    private static let locationKey = "weather_widget_location_v1"
    private static let unitPrefsKey = "weather_widget_unit_prefs_v1"

    /// Called once at launch, and again by the background task the system
    /// wakes the app with when something has arrived.
    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.delegate == nil { session.delegate = self }
        if session.activationState == .activated {
            file(session.receivedApplicationContext)
        } else {
            session.activate()
        }
    }

    /// For the WatchConnectivity background task: let what's in flight land
    /// before the system suspends the app again.
    func receivePending() async {
        activate()
        let deadline = Date().addingTimeInterval(10)
        while WCSession.isSupported(), WCSession.default.hasContentPending, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private struct Stamp: Decodable {
        let locationName: String
        let updatedAt: Date
        let placeID: String?
        let temperatureUnit: String?

        /// Which place, in which units: a record for another place, or in
        /// units the phone has since changed to, replaces the one on file
        /// whatever its age.
        var identity: String {
            "\(placeID ?? locationName)|\(temperatureUnit ?? "")"
        }
    }

    private func file(_ payload: [String: Any]) {
        guard let defaults = UserDefaults(suiteName: WatchSnapshotStore.appGroup) else { return }
        var changed = false

        for key in [Self.locationKey, Self.unitPrefsKey] {
            if let record = payload[key] as? Data, record != defaults.data(forKey: key) {
                defaults.set(record, forKey: key)
                changed = true
            }
        }

        if let incoming = payload[Self.snapshotKey] as? Data {
            let decoder = JSONDecoder()
            let new = try? decoder.decode(Stamp.self, from: incoming)
            let old = defaults.data(forKey: Self.snapshotKey)
                .flatMap { try? decoder.decode(Stamp.self, from: $0) }
            let accept: Bool
            if let new, let old {
                accept = new.identity != old.identity || new.updatedAt >= old.updatedAt
            } else {
                accept = new != nil
            }
            if accept, incoming != defaults.data(forKey: Self.snapshotKey) {
                defaults.set(incoming, forKey: Self.snapshotKey)
                changed = true
            }
        }

        guard changed else { return }
        WidgetCenter.shared.reloadTimelines(ofKind: "HazeComplication")
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didReceive, object: nil)
        }
    }
}

extension WatchReceiver: WCSessionDelegate {
    func session(_ session: WCSession,
                 activationDidCompleteWith activationState: WCSessionActivationState,
                 error: Error?) {
        guard activationState == .activated else { return }
        file(session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        file(applicationContext)
    }

    /// Complication transfers arrive as user info.
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        file(userInfo)
    }
}
