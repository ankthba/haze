//
//  Connection.swift
//  Weather
//
//  Whether the phone will let Haze online, and why not when it won't. The
//  loading page used to wait on a connection without end; now a request fails
//  in its own time, this says what to do about it, and the page tries again
//  by itself when the way is clear.
//

import Foundation
import Network

@MainActor
final class Connection {
    static let shared = Connection()

    enum Problem: Equatable {
        case offline
        /// Mobile data is switched off for Haze alone, in the phone's Settings.
        case mobileDataOff

        var message: String {
            switch self {
            case .offline:
                "You’re offline. Haze will try again when you’re connected."
            case .mobileDataOff:
                "Mobile data is off for Haze. Turn it on in Settings, or connect to Wi-Fi."
            }
        }
    }

    /// Nil when there's a way out, though not a promise anything answers.
    private(set) var problem: Problem?
    /// Called when the network changes to one that can be used.
    var onUsable: (() -> Void)?

    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let problem = Self.problem(status: path.status, reason: path.unsatisfiedReason)
            Task { @MainActor in Connection.shared.update(problem) }
        }
        monitor.start(queue: DispatchQueue(label: "haze.connection"))
    }

    private func update(_ problem: Problem?) {
        self.problem = problem
        if problem == nil { onUsable?() }
    }

    nonisolated static func problem(status: NWPath.Status, reason: NWPath.UnsatisfiedReason) -> Problem? {
        // `.requiresConnection` can still come up when asked, so it's no reason
        // to tell someone they're offline.
        guard status == .unsatisfied else { return nil }
        return reason == .cellularDenied ? .mobileDataOff : .offline
    }
}
