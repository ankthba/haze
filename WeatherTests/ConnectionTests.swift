//
//  ConnectionTests.swift
//  WeatherTests
//
//  What the failed page says when the phone itself is the reason. A switch
//  that's off for Haze alone must never read as being offline: everything
//  else on the phone is working, and that is the clue.
//

import Network
import Testing
@testable import Haze_Weather

struct ConnectionTests {
    @Test func mobileDataOffForHazeIsNamed() {
        #expect(Connection.problem(status: .unsatisfied, reason: .cellularDenied) == .mobileDataOff)
    }

    @Test func noNetworkIsOffline() {
        #expect(Connection.problem(status: .unsatisfied, reason: .notAvailable) == .offline)
    }

    @Test func aUsableOrWaitingPathIsNoProblem() {
        #expect(Connection.problem(status: .satisfied, reason: .notAvailable) == nil)
        #expect(Connection.problem(status: .requiresConnection, reason: .cellularDenied) == nil)
    }
}
