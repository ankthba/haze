//
//  WatchBridge.swift
//  Weather
//
//  The watch can't read the phone's App Group: a group container lives on
//  one device. So whenever the phone publishes the widgets' records (the
//  snapshot, and the place and units it was made for), it hands the same
//  bytes to the watch over WatchConnectivity, where `WatchReceiver` files them
//  into the watch's own group for the app and its complications. With the
//  place on file the watch can also fetch its own forecast once the phone's
//  goes stale, so the wrist is never blank.
//
//  The application context always carries the latest pair (it replaces
//  whatever was pending); a complication transfer, which wakes the watch at
//  once but is budgeted by the system, rides along at most every twenty
//  minutes while a Haze complication is on a watch face.
//

#if os(iOS)
import Foundation
import WatchConnectivity

@MainActor
final class WatchBridge: NSObject {
    static let shared = WatchBridge()

    /// The App Group records the watch reads, under the same keys.
    nonisolated static let keys = ["weather_widget_snapshot_v1", "weather_widget_location_v1",
                                   "weather_widget_unit_prefs_v1"]
    /// The system allows about fifty complication transfers a day and the
    /// page reloads every few minutes, so one is spent only when the face
    /// would change, and then no more than once every forty minutes (a new
    /// place goes at once), keeping a few in reserve.
    private static let complicationInterval: TimeInterval = 40 * 60
    private static let complicationReserve = 5
    private static let lastTransferKey = "watch_complication_transfer_v1"

    private var session: WCSession? {
        WCSession.isSupported() ? WCSession.default : nil
    }

    /// Called once at launch. Activation is asynchronous; whatever is on file
    /// goes across as soon as it completes.
    func activate() {
        guard let session, session.delegate == nil else { return }
        session.delegate = self
        session.activate()
    }

    /// Forward what the widgets were just given.
    func publish() {
        guard let session, session.activationState == .activated,
              session.isPaired, session.isWatchAppInstalled else { return }
        let defaults = UserDefaults(suiteName: WeatherSnapshotStore.appGroup)
        var payload: [String: Any] = [:]
        for key in Self.keys {
            if let data = defaults?.data(forKey: key) { payload[key] = data }
        }
        guard !payload.isEmpty else { return }
        // A context identical to the last one is never delivered again, and
        // two loads in a row can produce byte-identical records; the stamp
        // keeps a deliberate refresh from being dropped.
        payload["sentAt"] = Date().timeIntervalSince1970

        try? session.updateApplicationContext(payload)

        if session.isComplicationEnabled,
           session.remainingComplicationUserInfoTransfers > Self.complicationReserve,
           let face = Self.face(of: payload["weather_widget_snapshot_v1"] as? Data),
           shouldSpendTransfer(on: face) {
            session.transferCurrentComplicationUserInfo(payload)
            UserDefaults.standard.set(["face": face.joined(separator: "|"),
                                       "place": face[0],
                                       "at": Date().timeIntervalSince1970],
                                      forKey: Self.lastTransferKey)
        }
    }

    /// What a complication shows: place, temperature, sky, high and low.
    private static func face(of snapshot: Data?) -> [String]? {
        struct Face: Decodable {
            let locationName: String
            let temperatureText: String
            let conditionSymbol: String
            let highText: String
            let lowText: String
        }
        guard let snapshot, let face = try? JSONDecoder().decode(Face.self, from: snapshot) else { return nil }
        return [face.locationName, face.temperatureText, face.conditionSymbol, face.highText, face.lowText]
    }

    private func shouldSpendTransfer(on face: [String]) -> Bool {
        guard let last = UserDefaults.standard.dictionary(forKey: Self.lastTransferKey),
              let lastFace = last["face"] as? String,
              let lastPlace = last["place"] as? String,
              let lastAt = last["at"] as? TimeInterval else { return true }
        if face.joined(separator: "|") == lastFace { return false }
        if face[0] != lastPlace { return true }
        return Date().timeIntervalSince1970 - lastAt >= Self.complicationInterval
    }
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        guard activationState == .activated else { return }
        Task { @MainActor in self.publish() }
    }

    /// A newly paired or newly installed watch app gets what's on file.
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.publish() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// Switching watches deactivates the session; the next one needs it back.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }
}
#endif
