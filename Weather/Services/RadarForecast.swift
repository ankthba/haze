//
//  RadarForecast.swift
//  Weather
//
//  The hours ahead on the radar, for everywhere no service publishes them as
//  tiles. The forecast model is asked for the rain at a grid of points around
//  the place, and each step is painted from that grid in the radar's colours.
//
//  The points are some fifty kilometres apart, so a lone shower is one point,
//  and joined up plainly it comes out as a perfect disc. Rain doesn't look like
//  that. A fixed grain breaks the edges and mottles the inside, the way showers
//  of that size do; where the rain is and how much there is stay the model's.
//

import CoreGraphics
import CoreLocation
import Foundation
import MapKit

/// Rain over a patch of ground at one moment: millimetres an hour at evenly
/// spaced points, rows running north to south.
nonisolated struct RadarGrid: Sendable {
    let ground: MKMapRect
    let columns: Int
    let rows: Int
    let rain: [Float]

    /// Pixels drawn between two neighbouring points.
    private static let detail = 22

    @concurrent
    func picture() async -> RadarPicture? {
        let width = (columns - 1) * Self.detail, height = (rows - 1) * Self.detail
        // Worked in square roots, which keeps a downpour from swamping the
        // drizzle beside it when the points are joined up.
        let roots = rain.map { $0.squareRoot() }
        func root(_ column: Int, _ row: Int) -> Float {
            roots[min(max(row, 0), rows - 1) * columns + min(max(column, 0), columns - 1)]
        }
        // Catmull-Rom weights: a smooth surface through every point.
        let weights: [[Float]] = (0..<Self.detail).map { step in
            let t = (Float(step) + 0.5) / Float(Self.detail), s = 1 - t
            return [-t * s * s / 2, 1 + t * t * (3 * t - 5) / 2,
                    1 + s * s * (3 * s - 5) / 2, -s * t * t / 2]
        }

        /// The rain between the points, at a place given in pixels.
        func smooth(_ x: Float, _ y: Float) -> Float {
            let px = Int(min(max(x, 0), Float(width - 1))), py = Int(min(max(y, 0), Float(height - 1)))
            let column = px / Self.detail, row = py / Self.detail
            let across = weights[px % Self.detail], down = weights[py % Self.detail]
            var value: Float = 0
            for j in 0..<4 {
                var line: Float = 0
                for i in 0..<4 { line += across[i] * root(column + i - 1, row + j - 1) }
                value += down[j] * line
            }
            return max(0, value)
        }

        let grain = RadarGrain.shared
        // How far an edge may be pushed about: under the points' own spacing.
        let push = Float(Self.detail) * 1.5
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            // The patch fades out at its rim instead of ending in a line.
            let rimY = Float(min(y, height - 1 - y)) / Float(Self.detail * 2)
            for x in 0..<width {
                let bend = grain.at(x, y)
                let value = smooth(Float(x) + bend.x * push, Float(y) + bend.y * push)
                let rim = min(1, min(rimY, Float(min(x, width - 1 - x)) / Float(Self.detail * 2)))
                let color = RadarInk.color(rain: value * value, grain: bend.z)
                let alpha = color.w * rim, at = (y * width + x) * 4
                pixels[at] = UInt8(color.x * alpha * 255)
                pixels[at + 1] = UInt8(color.y * alpha * 255)
                pixels[at + 2] = UInt8(color.z * alpha * 255)
                pixels[at + 3] = UInt8(alpha * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true,
                                  intent: .defaultIntent) else { return nil }
        return RadarPicture(image: image, ground: ground)
    }
}

/// A square of soft noise, made once: two channels that push edges about and
/// one that mottles. It stays put on the ground from one step to the next, so
/// nothing shimmers as the hours play.
nonisolated struct RadarGrain: Sendable {
    static let shared = RadarGrain()
    private static let side = 512
    private let values: [SIMD3<Float>]

    func at(_ x: Int, _ y: Int) -> SIMD3<Float> {
        values[(y & (Self.side - 1)) * Self.side + (x & (Self.side - 1))]
    }

    private init() {
        func hash(_ x: Int, _ y: Int, _ seed: Int) -> Float {
            var h = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263 &+ seed &* 1_274_126_177)
            h = (h ^ (h >> 13)) &* 1_274_126_177
            return Float((h ^ (h >> 16)) & 0xFFFF) / 32_767.5 - 1
        }
        /// Smoothed noise with a cell every `cell` pixels, wrapping at the side.
        func noise(_ x: Int, _ y: Int, cell: Int, seed: Int) -> Float {
            let count = Self.side / cell, cx = x / cell, cy = y / cell
            func ease(_ t: Float) -> Float { t * t * t * (t * (t * 6 - 15) + 10) }
            let u = ease(Float(x % cell) / Float(cell)), v = ease(Float(y % cell) / Float(cell))
            let nx = (cx + 1) % count, ny = (cy + 1) % count
            let top = hash(cx, cy, seed) * (1 - u) + hash(nx, cy, seed) * u
            let foot = hash(cx, ny, seed) * (1 - u) + hash(nx, ny, seed) * u
            return top * (1 - v) + foot * v
        }
        func layered(_ x: Int, _ y: Int, from cell: Int, seed: Int) -> Float {
            var sum: Float = 0, weight: Float = 0.52, size = cell
            for octave in 0..<4 where size >= 2 {
                sum += weight * noise(x, y, cell: size, seed: seed + octave)
                weight *= 0.55
                size /= 2
            }
            return sum
        }
        values = (0..<Self.side * Self.side).map { i in
            let x = i % Self.side, y = i / Self.side
            return [layered(x, y, from: 32, seed: 11), layered(x, y, from: 32, seed: 47),
                    layered(x, y, from: 16, seed: 83)]
        }
    }
}

/// RainViewer's colours, so the forecast carries on from the radar in the
/// same ink.
nonisolated enum RadarInk {
    /// Echo strength in dBZ, and the colour and opacity it is drawn in.
    static let stops: [(dbz: Float, ink: SIMD4<Float>)] = [
        (10, [0.53, 0.80, 0.87, 0]), (14, [0.53, 0.83, 0.90, 0.6]),
        (20, [0.10, 0.64, 0.88, 0.85]), (27, [0.00, 0.47, 0.70, 0.95]),
        (34, [0.00, 0.33, 0.53, 1]), (38, [1.00, 0.88, 0.10, 1]),
        (43, [1.00, 0.60, 0.00, 1]), (48, [1.00, 0.27, 0.00, 1]),
        (54, [0.76, 0.00, 0.00, 1])]

    /// `grain`, -1 to 1, makes a spot stronger or weaker than its surroundings.
    static func color(rain: Float, grain: Float) -> SIMD4<Float> {
        guard rain > 0.03 else { return .zero }
        // Marshall and Palmer's rule from rain to the echo it returns.
        let dbz = 10 * log10(200 * pow(rain, 1.6)) + grain * 13
        guard dbz > stops[0].dbz else { return .zero }
        for i in 1..<stops.count where dbz <= stops[i].dbz {
            let part = (dbz - stops[i - 1].dbz) / (stops[i].dbz - stops[i - 1].dbz)
            return stops[i - 1].ink + (stops[i].ink - stops[i - 1].ink) * part
        }
        return stops[stops.count - 1].ink
    }
}

/// Fetches those grids, and keeps the last few places' for a while: every
/// point counts against the forecast service's daily allowance.
actor RadarForecast {
    static let shared = RadarForecast()

    struct Step: Sendable {
        let time: Date
        let grid: RadarGrid
    }

    /// How the points are laid out. A phone's map is tall; the wide layout's
    /// can fill a page on its side, and rain that stopped partway across it
    /// would read as dry ground.
    private struct Layout {
        let columns: Int, rows: Int
        /// Degrees of longitude across. The map opens on six, more if it's
        /// wide, and lets the reader wander half again as far.
        let reach: Double
        static let tall = Layout(columns: 16, rows: 18, reach: 9.6)
        static let wide = Layout(columns: 23, rows: 13, reach: 18)
    }
    private static let keepFor: TimeInterval = 20 * 60

    private var kept: [String: (steps: [Step], asked: Date)] = [:]

    /// Every half hour for the next twelve. Empty when it can't be had.
    func steps(around center: CLLocationCoordinate2D, isWide: Bool) async -> [Step] {
        let key = String(format: "%.1f,%.1f,%@", center.latitude, center.longitude, isWide ? "wide" : "tall")
        kept = kept.filter { Date().timeIntervalSince($0.value.asked) < Self.keepFor }
        if let known = kept[key] { return known.steps.filter { $0.time > Date() } }
        guard let steps = try? await Self.fetch(around: center, layout: isWide ? .wide : .tall), !steps.isEmpty else { return [] }
        kept[key] = (steps, Date())
        return steps
    }

    private static func fetch(around center: CLLocationCoordinate2D, layout: Layout) async throws -> [Step] {
        let columns = layout.columns, rows = layout.rows
        let middle = MKMapPoint(center)
        let gap = MKMapSize.world.width * layout.reach / 360 / Double(columns - 1)
        let ground = MKMapRect(x: middle.x - gap * Double(columns - 1) / 2,
                               y: middle.y - gap * Double(rows - 1) / 2,
                               width: gap * Double(columns - 1), height: gap * Double(rows - 1))
        let points = (0..<rows).flatMap { row in
            (0..<columns).map { column -> CLLocationCoordinate2D in
                MKMapPoint(x: ground.minX + gap * Double(column),
                           y: min(max(ground.minY + gap * Double(row), 0), MKMapSize.world.height - 1)).coordinate
            }
        }
        func list(_ value: (CLLocationCoordinate2D) -> Double) -> String {
            points.map { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value($0)) }
                .joined(separator: ",")
        }
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        components?.queryItems = [
            .init(name: "latitude", value: list(\.latitude)),
            // A patch across the date line comes back round to the other side.
            .init(name: "longitude", value: list { ($0.longitude + 540).truncatingRemainder(dividingBy: 360) - 180 }),
            .init(name: "minutely_15", value: "precipitation"),
            .init(name: "forecast_minutely_15", value: "50"),
            .init(name: "timeformat", value: "unixtime")]
        guard let url = components?.url else { return [] }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 12))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        let places = try JSONDecoder().decode([Answer].self, from: data).map(\.minutely)
        guard places.count == points.count, let times = places.first?.time else { return [] }

        // Each reading is the fall over the quarter hour before it; two make a
        // half hour, and twice that is the rate an hour.
        return stride(from: 2, to: times.count, by: 2).compactMap { i in
            let time = Date(timeIntervalSince1970: times[i])
            guard time.timeIntervalSinceNow > 5 * 60 else { return nil }
            let rain = places.map { place -> Float in
                guard place.precipitation.indices.contains(i) else { return 0 }
                return 2 * ((place.precipitation[i - 1] ?? 0) + (place.precipitation[i] ?? 0))
            }
            return Step(time: time, grid: RadarGrid(ground: ground, columns: columns, rows: rows, rain: rain))
        }
    }

    private nonisolated struct Answer: Decodable {
        struct Series: Decodable {
            let time: [TimeInterval]
            let precipitation: [Float?]
        }
        let minutely: Series
        enum CodingKeys: String, CodingKey { case minutely = "minutely_15" }
    }
}
