// Bakes the app's cloud deck (SkyWeather.metal) into still images for the
// widgets, which can't run a shader. usage: clouds <out dir>
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func fract(_ x: Double) -> Double { x - floor(x) }
func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t)
}
func hash21(_ x: Double, _ y: Double) -> Double {
    var p = (fract(x * 0.1031), fract(y * 0.1031), fract(x * 0.1031))
    let d = p.0 * (p.1 + 33.33) + p.1 * (p.2 + 33.33) + p.2 * (p.0 + 33.33)
    p = (p.0 + d, p.1 + d, p.2 + d)
    return fract((p.0 + p.1) * p.2)
}
func noise(_ x: Double, _ y: Double) -> Double {
    let ix = floor(x), iy = floor(y), fx = x - ix, fy = y - iy
    let ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy)
    return mix(mix(hash21(ix, iy), hash21(ix + 1, iy), ux),
               mix(hash21(ix, iy + 1), hash21(ix + 1, iy + 1), ux), uy)
}
func fbm(_ x: Double, _ y: Double, _ octaves: Int) -> Double {
    var v = 0.0, amp = 0.5, px = x, py = y
    for _ in 0..<octaves {
        v += amp * noise(px, py)
        (px, py) = (1.6 * px - 1.2 * py, 1.2 * px + 1.6 * py)
        amp *= 0.5
    }
    return v
}

struct Sky { let name: String; let coverage, scale, softness, seedX, seedY: Double }
let skies = [
    Sky(name: "cloud-1", coverage: 0.22, scale: 1.9, softness: 0.20, seedX: 31.7, seedY: 112.3),
    Sky(name: "cloud-2", coverage: 0.48, scale: 1.7, softness: 0.22, seedX: 87.1, seedY: 19.4),
    Sky(name: "cloud-3", coverage: 0.78, scale: 1.4, softness: 0.28, seedX: 150.6, seedY: 64.9),
    Sky(name: "cloud-4", coverage: 1.00, scale: 1.2, softness: 0.36, seedX: 203.2, seedY: 171.8),
]
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let W = 720, H = 480
let light = (0.80, 0.10)

for sky in skies {
    var px = [UInt8](repeating: 0, count: W * H * 4)
    for j in 0..<H { for i in 0..<W {
        let u = (Double(i) + 0.5) / Double(W), v = (Double(j) + 0.5) / Double(H)
        let aspect = Double(W) / Double(H)
        // The same plane overhead as the app, with the horizon kept below
        // the frame so cloud reaches the bottom of a widget.
        let elevation = 1.25 - v
        let depth = 1.0 / (elevation + 0.30)
        let x = (u - 0.5) * aspect * depth * sky.scale + sky.seedX
        let y = depth * sky.scale + sky.seedY
        var lx = light.0 - u, ly = light.1 - v
        let ll = (lx * lx + ly * ly + 0.09).squareRoot(); lx /= ll; ly /= ll
        let wx = fbm(x * 0.7, y * 0.7, 3) - 0.5, wy = fbm(x * 0.7 + 5.2, y * 0.7 + 1.3, 3) - 0.5
        let n = fbm(x + 1.1 * wx, y + 1.1 * wy, 5)
        let nl = fbm(x + lx * 0.22 + 1.1 * wx, y + ly * 0.22 + 1.1 * wy, 3)
        var threshold = mix(0.64, 0.24, sky.coverage) + (0.24 - sky.softness) * 0.5
        threshold -= smoothstep(0.82, 1.0, sky.coverage) * 0.16
        let density = smoothstep(threshold, threshold + sky.softness, n)
        var b = min(max(0.58 + (n - nl) * 2.4, 0), 1)
        b *= mix(1.0, 0.70, smoothstep(0.45, 1.0, density) * sky.coverage)
        // Sunlit white down to a blue-grey underside; the widget tints it.
        let r = mix(0.56, 1.0, b), g = mix(0.63, 1.0, b), bl = mix(0.75, 1.0, b)
        let a = density * (0.80 + 0.14 * sky.coverage)
        let o = (j * W + i) * 4
        px[o] = UInt8(r * a * 255); px[o + 1] = UInt8(g * a * 255)
        px[o + 2] = UInt8(bl * a * 255); px[o + 3] = UInt8(a * 255)
    } }
    let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent(sky.name + ".png") as CFURL,
                                               UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}
