//
//  ForecastRouteTests.swift
//  WeatherTests
//
//  A page must never depend on one address, and never wait without end.
//

import Foundation
import Testing
@testable import Haze_Weather

struct ForecastRouteTests {
    private let favour = ForecastRoute.Favour()
    private let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=37.57&longitude=126.98")!

    private actor Log {
        var hosts: [String] = []
        func add(_ host: String) { hosts.append(host) }
    }

    private static func reply(_ request: URLRequest, _ status: Int = 200) -> (Data, URLResponse) {
        (Data(request.url!.host()!.utf8),
         HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private func ask(headStart: Duration = .milliseconds(40),
                     _ fetch: @escaping ForecastRoute.Fetch) async throws -> (String, Int) {
        let (data, response) = try await ForecastRoute.data(from: url, headStart: headStart,
                                                            pause: .milliseconds(5), favour: favour, fetch: fetch)
        return (String(decoding: data, as: UTF8.self), (response as! HTTPURLResponse).statusCode)
    }

    @Test func aSilentServerIsPassedOver() async throws {
        let answer = try await ask { request in
            if request.url!.host() == ForecastRoute.hosts[0] { try await Task.sleep(for: .seconds(60)) }
            return Self.reply(request)
        }
        #expect(answer.0 == ForecastRoute.hosts[1])
        // And isn't waited for again.
        let log = Log()
        _ = try await ask(headStart: .seconds(5)) { await log.add($0.url!.host()!); return Self.reply($0) }
        #expect(await log.hosts == [ForecastRoute.hosts[1]])
    }

    @Test func refusalsAndServerErrorsMoveOn() async throws {
        let answer = try await ask(headStart: .seconds(5)) { request in
            switch request.url!.host() {
            case ForecastRoute.hosts[0]: throw URLError(.cannotConnectToHost)
            case ForecastRoute.hosts[1]: return Self.reply(request, 503)
            default: return Self.reply(request)
            }
        }
        #expect(answer.0 == ForecastRoute.hosts[2])
    }

    @Test func noRouteIsAnErrorNotAWait() async throws {
        await #expect(throws: URLError.self) {
            _ = try await ask(headStart: .seconds(5)) { _ in throw URLError(.notConnectedToInternet) }
        }
    }

    @Test func theRateLimitIsNotDodged() async throws {
        let log = Log()
        let answer = try await ask { await log.add($0.url!.host()!); return Self.reply($0, 429) }
        #expect(answer.1 == 429)
        #expect(await log.hosts == [ForecastRoute.hosts[0]])
    }

    @Test func theLongRangeAddressIsAskedForEveryHour() {
        let asked = ForecastRoute.request(url, via: ForecastRoute.hosts[1])?.url?.query() ?? ""
        #expect(asked.contains("temporal_resolution=hourly"))
        #expect(asked.contains("latitude=37.57"))
    }

    @Test func everyTargetHasTheSameCopy() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let ours = try String(contentsOf: root.appending(path: "Weather/Services/ForecastRoute.swift"), encoding: .utf8)
        for folder in ["WeatherWidget", "HazeWatch", "HazeWatchComplications"] {
            let copy = try String(contentsOf: root.appending(path: "\(folder)/ForecastRoute.swift"), encoding: .utf8)
            #expect(copy == ours, "\(folder)")
        }
    }
}
