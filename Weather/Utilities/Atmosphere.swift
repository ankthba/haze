//
//  Atmosphere.swift
//  Weather
//
//  The color of the sky, worked out rather than chosen. Sunlight is followed
//  through a round atmosphere: air scatters the blue out of it, ozone takes
//  the middle, haze scatters everything forward, and near the horizon it has
//  crossed so much of all three that only the reds arrive. What reaches the
//  eye from each direction is what gets drawn, so a sunset is deep blue
//  overhead, pale, then gold and red low down, in the proportions a real one
//  has, and a hazy evening goes duller and redder because the air is thicker.
//
//  The model is the usual one (Rayleigh, Mie and ozone, with the light that
//  has bounced more than once added after Hillaire 2020). It runs once per
//  picture, off the main thread, into a small image: the sky has no detail.
//

import CoreGraphics
import Foundation
import simd

nonisolated struct Atmosphere: Sendable {
    /// How hazy the air is: 1 is a clean day, 6 is thick.
    let haze: Double

    private typealias RGB = SIMD3<Double>

    // Kilometres throughout. Colors are linear, red to blue.
    private static let ground = 6360.0, top = 6460.0
    private static let rayleigh = RGB(5.802, 13.558, 33.1) * 1e-3
    /// Ozone's band peaks at 600 nm, so it takes red as well as green: that is
    /// what makes dusk blue rather than violet.
    private static let ozone = RGB(1.25, 1.881, 0.085) * 1e-3
    /// Sunlight above the air, against a daylight white balance: a little
    /// short of red, which is what keeps the top of a dusk sky blue.
    private static let sunlight = RGB(0.80, 0.96, 1.10)
    private static let mieScattering = 3.996e-3, mieExtinction = 4.440e-3

    private let transmittance: [RGB]      // height × sun angle
    private let bounced: [RGB]            // height × sun angle
    private static let tw = 96, th = 32, bw = 24, bh = 12

    init(haze: Double) {
        self.haze = haze
        var table = [RGB](repeating: .zero, count: Self.tw * Self.th)
        for j in 0..<Self.th {
            let r = Self.ground + 0.001 + (Self.top - Self.ground - 0.002) * pow(Double(j) / Double(Self.th - 1), 2)
            for i in 0..<Self.tw {
                table[j * Self.tw + i] = Self.through(r: r, mu: Self.mu(i, Self.tw), haze: haze)
            }
        }
        transmittance = table
        var again = [RGB](repeating: .zero, count: Self.bw * Self.bh)
        for j in 0..<Self.bh {
            let r = Self.ground + 0.01 + (Self.top - Self.ground - 0.02) * pow(Double(j) / Double(Self.bh - 1), 2)
            for i in 0..<Self.bw {
                again[j * Self.bw + i] = Self.secondLight(r: r, sunMu: Self.mu(i, Self.bw), haze: haze, table: table)
            }
        }
        bounced = again
    }

    // MARK: Air

    /// The sun angles are packed around the horizon, where everything happens.
    private static func mu(_ i: Int, _ n: Int) -> Double {
        let x = Double(i) / Double(n - 1) * 2 - 1
        return x * x * x * 0.7 + x * 0.3
    }
    private static func index(_ mu: Double, _ n: Int) -> Double {
        // Newton's method on the curve above; three steps is plenty.
        var x = mu < 0 ? -pow(-mu, 0.45) : pow(mu, 0.45)
        for _ in 0..<5 { x -= (x * x * x * 0.7 + x * 0.3 - mu) / (2.1 * x * x + 0.3) }
        return min(max((x + 1) / 2, 0), 1) * Double(n - 1)
    }
    private static func sample(_ t: [RGB], _ w: Int, _ h: Int, r: Double, mu: Double) -> RGB {
        let y = min(max((r - ground) / (top - ground), 0), 1).squareRoot() * Double(h - 1), x = index(mu, w)
        let x0 = min(Int(x), w - 2), y0 = min(Int(y), h - 2)
        let fx = x - Double(x0), fy = y - Double(y0)
        let a = t[y0 * w + x0] * (1 - fx) + t[y0 * w + x0 + 1] * fx
        let b = t[(y0 + 1) * w + x0] * (1 - fx) + t[(y0 + 1) * w + x0 + 1] * fx
        return a * (1 - fy) + b * fy
    }

    private static func medium(_ height: Double, _ haze: Double) -> (scatterR: RGB, scatterM: Double, extinction: RGB) {
        let air = rayleigh * exp(-height / 8)
        let dust = exp(-height / 1.2) * haze
        let layer = ozone * max(0, 1 - abs(height - 25) / 15)
        return (air, mieScattering * dust, air + RGB(repeating: mieExtinction * dust) + layer)
    }

    /// Distance to the edge of the air, or to the ground if that comes first.
    private static func reach(r: Double, mu: Double) -> (distance: Double, hitsGround: Bool) {
        let g = r * r * (mu * mu - 1) + ground * ground
        if mu < 0, g >= 0 { return (max(0, -r * mu - g.squareRoot()), true) }
        return (max(0, -r * mu + max(0, r * r * (mu * mu - 1) + top * top).squareRoot()), false)
    }

    private static func through(r: Double, mu: Double, haze: Double) -> RGB {
        let (d, hits) = reach(r: r, mu: mu)
        if hits { return .zero }
        let n = 48, dt = d / Double(n)
        var depth = RGB.zero
        for k in 0..<n {
            let t = (Double(k) + 0.5) * dt
            depth += medium((r * r + t * t + 2 * r * mu * t).squareRoot() - ground, haze).extinction * dt
        }
        return RGB(exp(-depth.x), exp(-depth.y), exp(-depth.z))
    }

    /// Light that has already bounced at least once, arriving from all round.
    private static func secondLight(r: Double, sunMu: Double, haze: Double, table: [RGB]) -> RGB {
        var light = RGB.zero, kept = RGB.zero
        let na = 6, nz = 8, sunSin = max(0, 1 - sunMu * sunMu).squareRoot()
        for iz in 0..<nz {
            let mu = 1 - 2 * (Double(iz) + 0.5) / Double(nz), s = (1 - mu * mu).squareRoot()
            for ia in 0..<na {
                let phi = 2 * Double.pi * (Double(ia) + 0.5) / Double(na)
                let (d, hits) = reach(r: r, mu: mu)
                let n = 16, dt = d / Double(n)
                var path = RGB(repeating: 1)
                for k in 0..<n {
                    let t = (Double(k) + 0.5) * dt
                    let rr = (r * r + t * t + 2 * r * mu * t).squareRoot()
                    let m = medium(rr - ground, haze)
                    let sun = (r * sunMu + t * (mu * sunMu + s * sunSin * cos(phi))) / rr
                    let scatter = m.scatterR + RGB(repeating: m.scatterM)
                    let step = RGB(exp(-m.extinction.x * dt), exp(-m.extinction.y * dt), exp(-m.extinction.z * dt))
                    light += path * scatter * sample(table, tw, th, r: rr, mu: sun) * dt / (4 * .pi)
                    kept += path * scatter * dt / (4 * .pi)
                    path *= step
                }
                if hits {
                    let up = (r * sunMu + d * (mu * sunMu + s * sunSin * cos(phi))) / ground
                    light += path * sample(table, tw, th, r: ground + 0.001, mu: up) * max(up, 0) * 0.2 / .pi
                }
            }
        }
        let count = Double(na * nz)
        light = light * 4 * .pi / count / (4 * .pi) * (4 * .pi)
        kept = kept * 4 * .pi / count
        light /= 4 * .pi
        return light / (RGB(repeating: 1) - simd_min(kept, RGB(repeating: 0.95)))
    }

    // MARK: Looking

    /// Radiance toward `elevation` and `azimuth` from the sun, in radians.
    private func light(elevation: Double, azimuth: Double, sun: Double) -> RGB {
        let r = Self.ground + 0.2, mu = sin(elevation), sunMu = sin(sun)
        let cosAngle = sin(elevation) * sin(sun) + cos(elevation) * cos(sun) * cos(azimuth)
        let phaseR = 3 / (16 * Double.pi) * (1 + cosAngle * cosAngle)
        let g = 0.78
        let phaseM = 3 / (8 * Double.pi) * (1 - g * g) * (1 + cosAngle * cosAngle)
            / ((2 + g * g) * pow(1 + g * g - 2 * g * cosAngle, 1.5))
        let (d, _) = Self.reach(r: r, mu: mu)
        let n = 40
        var out = RGB.zero, path = RGB(repeating: 1), last = 0.0
        for k in 0..<n {
            // Short steps near the eye, long ones far off.
            let end = d * pow(Double(k + 1) / Double(n), 2), dt = end - last, t = last + dt / 2
            last = end
            let rr = (r * r + t * t + 2 * r * mu * t).squareRoot()
            let m = Self.medium(rr - Self.ground, haze)
            let here = (r * sunMu + t * cosAngle) / rr
            let direct = Self.sample(transmittance, Self.tw, Self.th, r: rr, mu: here)
            let rest = Self.sample(bounced, Self.bw, Self.bh, r: rr, mu: here)
            let source = direct * (m.scatterR * phaseR + RGB(repeating: m.scatterM * phaseM))
                + rest * (m.scatterR + RGB(repeating: m.scatterM))
            let step = RGB(exp(-m.extinction.x * dt), exp(-m.extinction.y * dt), exp(-m.extinction.z * dt))
            // The exact integral over the step, so long ones stay honest.
            out += path * source * (RGB(repeating: 1) - step) / m.extinction
            path *= step
        }
        return out * Self.sunlight
    }

    /// The view west (or east): the horizon just under the foot of the frame,
    /// blue overhead at the top. `sunX` is where along it the sun is.
    func picture(sunElevation: Double, sunX: Double = 0.5,
                 width: Int = 40, height: Int = 88) -> CGImage? {
        let sun = sunElevation * .pi / 180
        var pixels = [RGB](repeating: .zero, count: width * height)
        for y in 0..<height {
            let v = Double(y) / Double(height - 1)
            // Wide-angle: more sky toward the top, the horizon given room.
            let elevation = (4 + 56 * pow(1 - v, 1.3)) * .pi / 180
            for x in 0..<width {
                let azimuth = (Double(x) / Double(width - 1) - sunX) * 62 * .pi / 180
                pixels[y * width + x] = light(elevation: elevation, azimuth: azimuth, sun: sun)
            }
        }
        // Exposed as a camera would be: for the sky as a whole, a little under.
        let luma = pixels.map { $0.x * 0.2126 + $0.y * 0.7152 + $0.z * 0.0722 }
        let mean = exp(luma.reduce(0) { $0 + log($1 + 1e-9) } / Double(luma.count))
        let exposure = 0.135 / mean
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for (i, p) in pixels.enumerated() {
            let c = Self.display(p * exposure)
            bytes[i * 4] = UInt8(c.x * 255 + 0.5); bytes[i * 4 + 1] = UInt8(c.y * 255 + 0.5); bytes[i * 4 + 2] = UInt8(c.z * 255 + 0.5)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Film's shoulder, on brightness more than on hue, then sRGB.
    private static func display(_ c: RGB, color: Double = 1.2) -> RGB {
        let l = max(c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722, 1e-9)
        let whole = c * ((1 - exp(-l * 1.6)) / l)
        let each = RGB(1 - exp(-c.x * 1.6), 1 - exp(-c.y * 1.6), 1 - exp(-c.z * 1.6))
        // A camera renders color a little stronger than it measures it.
        let flat = whole * 0.45 + each * 0.55, gray = flat.x * 0.2126 + flat.y * 0.7152 + flat.z * 0.0722
        let mixed = simd_clamp(RGB(repeating: gray) + (flat - RGB(repeating: gray)) * color, .zero, RGB(repeating: 1))
        func encode(_ x: Double) -> Double { x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055 }
        return RGB(encode(mixed.x), encode(mixed.y), encode(mixed.z))
    }
}
