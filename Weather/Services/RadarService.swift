//
//  RadarService.swift
//  Weather
//
//  Builds a detailed radar timeline from free, no-key tile services:
//
//   • US (CONUS): the Iowa Environmental Mesonet (IEM) — observed NEXRAD
//     composite (N0Q) for the past ~12h, and HRRR simulated-reflectivity
//     forecast for the next ~12h. Both are real-radar-detailed 3 km tiles.
//   • Elsewhere, and in the US when IEM isn't answering: RainViewer global
//     radar (observed, ~past 2h). It allows each address only so many requests
//     a minute, so its frames use big tiles. It has no hours ahead, so those
//     are painted from the forecast model (see RadarForecast).
//

import Foundation
import CoreLocation

/// One time-step of the radar timeline — an XYZ tile template ({z}/{x}/{y}),
/// or a grid of forecast rain to paint.
struct RadarFrame: Identifiable {
    let time: Date
    let isForecast: Bool
    let urlTemplate: String
    /// The size its tiles are drawn at, in points, and the deepest zoom level
    /// the service has; closer in, that level's tiles are enlarged.
    var tileSize: Int = 256
    var maxZoom: Int = 10
    var grid: RadarGrid? = nil
    var id: TimeInterval { time.timeIntervalSince1970 }
}

struct RadarField {
    let center: CLLocationCoordinate2D
    let frames: [RadarFrame]

    /// First forecast frame — the "now" boundary.
    var nowIndex: Int { frames.firstIndex(where: { $0.isForecast }) ?? max(0, frames.count - 1) }
    /// Latest observed frame — what the preview thumbnail shows.
    var latestObservedIndex: Int { frames.lastIndex(where: { !$0.isForecast }) ?? nowIndex }

    var token: String {
        "\(center.latitude),\(center.longitude),\(frames.first?.id ?? 0),\(frames.count)"
    }
}

nonisolated struct RadarService {
    private static let iemBase = "https://mesonet.agron.iastate.edu/cache/tile.py/1.0.0"
    /// RainViewer palette for the non-US fallback (6 = NEXRAD Level-III).
    private static let rainViewerScheme = 6

    enum RadarError: Error { case noData }

    /// `includeForecast` is false for the cheap home-screen preview (it only needs
    /// the current observed frame).
    func buildField(center: CLLocationCoordinate2D, includeForecast: Bool = true,
                    isWide: Bool = false) async throws -> RadarField {
        if Self.isCONUS(center) {
            let field = Self.buildIEM(center: center, includeForecast: includeForecast)
            // The templates are only text: when the server behind them is down,
            // the map would sit bare. RainViewer covers the same ground.
            if await RadarHealth.shared.iemAnswers(probe: field.frames[field.latestObservedIndex]) {
                return field
            }
            return await Self.buildRainViewer(center: center, includeForecast: includeForecast, isWide: isWide) ?? field
        }
        guard let field = await Self.buildRainViewer(center: center, includeForecast: includeForecast, isWide: isWide) else { throw RadarError.noData }
        return field
    }

    // MARK: - US: IEM observed (past) + HRRR forecast (future)

    private static func buildIEM(center: CLLocationCoordinate2D, includeForecast: Bool) -> RadarField {
        var frames: [RadarFrame] = []
        let now = Date()

        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(identifier: "GMT")
        stamp.dateFormat = "yyyyMMddHHmm"

        // Past 12h of observed NEXRAD, every 30 min (most recent product is a few
        // minutes old, so step back from now-5min).
        let latest = floorToFiveMin(now).addingTimeInterval(-300)
        var t = latest.addingTimeInterval(-12 * 3600)
        while t <= latest {
            let ts = stamp.string(from: floorToFiveMin(t))
            let template = "\(iemBase)/ridge::USCOMP-N0Q-\(ts)/{z}/{x}/{y}.png"
            frames.append(RadarFrame(time: t, isForecast: false, urlTemplate: template))
            t = t.addingTimeInterval(30 * 60)
        }

        // Next 12h of HRRR simulated-reflectivity forecast, hourly. "-0" selects
        // the latest model run; its early hours sit ~now, so label from +1h.
        if includeForecast {
            for hour in 1...12 {
                let minutes = hour * 60
                let layer = String(format: "REFD-F%04d-0", minutes)
                let template = "\(iemBase)/hrrr::\(layer)/{z}/{x}/{y}.png"
                frames.append(RadarFrame(time: now.addingTimeInterval(Double(minutes) * 60),
                                         isForecast: true, urlTemplate: template))
            }
        }

        return RadarField(center: center, frames: frames)
    }

    // MARK: - Fallback: RainViewer global observed radar

    private static func buildRainViewer(center: CLLocationCoordinate2D,
                                        includeForecast: Bool, isWide: Bool) async -> RadarField? {
        async let ahead = includeForecast ? RadarForecast.shared.steps(around: center, isWide: isWide) : []
        guard let url = URL(string: "https://api.rainviewer.com/public/weather-maps.json"),
              let (data, response) = try? await URLSession.shared.data(from: url),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(RVMaps.self, from: data) else { return nil }

        let now = Date()
        // A 512 tile covers the ground of four 256 ones, for a quarter of the
        // requests.
        let all = (decoded.radar.past + (decoded.radar.nowcast ?? [])).sorted { $0.time < $1.time }
        let frames = all.map { f -> RadarFrame in
            let t = Date(timeIntervalSince1970: f.time)
            let template = "\(decoded.host)\(f.path)/512/{z}/{x}/{y}/\(rainViewerScheme)/1_1.png"
            return RadarFrame(time: t, isForecast: t > now, urlTemplate: template,
                              tileSize: 512, maxZoom: 7)
        }
        guard !frames.isEmpty else { return nil }
        #if DEBUG
        // `-hazeRadarStill`: the newest observed frame alone, for a store
        // screenshot that has to stay under RainViewer's request limit.
        if ProcessInfo.processInfo.arguments.contains("-hazeRadarStill"),
           let newest = frames.filter({ !$0.isForecast }).max(by: { $0.time < $1.time }) {
            return RadarField(center: center, frames: [newest])
        }
        #endif
        let forecast = await ahead.map {
            RadarFrame(time: $0.time, isForecast: true, urlTemplate: "",
                       tileSize: 512, maxZoom: 7, grid: $0.grid)
        }
        // The forecast takes over where the radar's own frames end.
        let newest = frames.map(\.time).max() ?? now
        return RadarField(center: center,
                          frames: frames + forecast.filter { $0.time > max(newest, now) })
    }

    // MARK: - Helpers

    private static func isCONUS(_ c: CLLocationCoordinate2D) -> Bool {
        c.latitude >= 21 && c.latitude <= 50 && c.longitude >= -125 && c.longitude <= -66
    }

    private static func floorToFiveMin(_ d: Date) -> Date {
        let s = d.timeIntervalSince1970
        return Date(timeIntervalSince1970: (s / 300).rounded(.down) * 300)
    }

    private struct RVMaps: Decodable {
        let host: String
        let radar: RVRadar
    }
    private struct RVRadar: Decodable {
        let past: [RVFrame]
        let nowcast: [RVFrame]?
    }
    private struct RVFrame: Decodable {
        let time: TimeInterval
        let path: String
    }
}

/// Whether the US radar server is up, asked with one tile and remembered for a
/// while, so the preview card and the full map don't each ask.
private actor RadarHealth {
    static let shared = RadarHealth()

    private var answer: (isUp: Bool, asked: Date)?
    private var asking: Task<Bool, Never>?

    func iemAnswers(probe frame: RadarFrame) async -> Bool {
        if let answer, Date().timeIntervalSince(answer.asked) < (answer.isUp ? 600 : 120) {
            return answer.isUp
        }
        if let asking { return await asking.value }
        // One mid-continent tile; every US frame is cut from the same layers.
        let address = frame.urlTemplate
            .replacingOccurrences(of: "{z}", with: "4")
            .replacingOccurrences(of: "{x}", with: "3")
            .replacingOccurrences(of: "{y}", with: "6")
        guard let url = URL(string: address) else { return true }
        let task = Task<Bool, Never> {
            let request = URLRequest(url: url, timeoutInterval: 4)
            guard let (_, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse else { return false }
            return http.statusCode < 500 && http.statusCode != 429
        }
        asking = task
        let isUp = await task.value
        asking = nil
        answer = (isUp, Date())
        return isUp
    }
}
