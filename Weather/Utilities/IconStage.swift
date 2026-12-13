//
//  IconStage.swift
//  Weather
//
//  Debug builds only, under `-hazeIcon <day|dawn|dusk|night|snow>`: the app's
//  own rendered sky in a square of exactly 1024 pixels with the wordmark on
//  it, for the home-screen icons to be photographed from. The icons are the
//  app's sky because they are made by it.
//

#if DEBUG && os(iOS)
import SwiftUI
import UIKit

struct IconStage: View {
    static var name: String? { UserDefaults.standard.string(forKey: "hazeIcon") }

    let name: String
    @State private var sim = PrecipSim()
    @State private var floor = PrecipColliders()
    @State private var capSim = PrecipSim()
    @State private var caps = PrecipColliders()

    /// A number from the launch arguments (which arrive as text), or the default.
    private func number(_ key: String, _ fallback: Double) -> Double {
        UserDefaults.standard.object(forKey: key) == nil ? fallback : UserDefaults.standard.double(forKey: key)
    }
    @Environment(\.displayScale) private var displayScale

    private var sunrise: Date { Date(timeIntervalSince1970: 1_780_000_000 - 1_780_000_000.truncatingRemainder(dividingBy: 86_400) + 6.5 * 3600) }
    private var sunset: Date { sunrise.addingTimeInterval(12.5 * 3600) }

    private var now: Date {
        let minutes: Double? = UserDefaults.standard.object(forKey: "hazeIconMinutes") == nil ? nil : number("hazeIconMinutes", 0)
        switch name {
        case "dawn":  return sunrise.addingTimeInterval((minutes ?? 14) * 60)
        case "dusk":  return sunset.addingTimeInterval((minutes ?? -8) * 60)
        case "night": return sunset.addingTimeInterval((minutes ?? 240) * 60)
        default:      return sunrise.addingTimeInterval((minutes ?? 375) * 60)
        }
    }

    private var current: CurrentWeather {
        let snow = name == "snow"
        let cover: Double? = UserDefaults.standard.object(forKey: "hazeIconCover") == nil ? nil : number("hazeIconCover", 0)
        return CurrentWeather(date: now, temperature: 12, apparentTemperature: 12,
                              code: snow ? 73 : 2, isDay: name != "night",
                              humidity: 60, precipitation: snow ? 1.2 : 0,
                              cloudCover: cover ?? (snow ? 92 : 46),
                              pressure: 1015, windSpeed: 7, windGust: 10, windDirection: 250,
                              uvIndex: nil, visibility: nil, dewPoint: nil)
    }

    private var scene: SkyScene {
        var scene = SkyScene.make(current: current, hour: nil, placeID: "icon", speedUnit: .kmh,
                                  precipInInches: false, now: now, sunrise: sunrise, sunset: sunset)
        // The cloud exactly as the app draws it; these only let a shot be tuned.
        scene.cirrus = number("hazeIconCirrus", scene.cirrus)
        scene.cloudOpacity = number("hazeIconOpacity", scene.cloudOpacity)
        scene.softness = number("hazeIconSoft", scene.softness)
        scene.horizon = number("hazeIconHorizon", scene.horizon)
        scene.cloudScale = number("hazeIconScale", scene.cloudScale)
        // (`-hazeIconCloud 1`: the cloud alone, white on black, to be an icon's
        // cloud layer: how bright a point is, is how much cloud is there.)
        if number("hazeIconCloud", 0) > 0 {
            scene.lit = 0xFFFFFF
            scene.shade = 0xFFFFFF
        }
        return scene
    }

    /// Where the word's ink goes in the square: the type size, the ink's box,
    /// and each letter's own box, all in the square's points.
    private struct Word {
        var size: CGFloat
        var ink: CGRect
        var letters: [CGRect]
        var xHeightTop: CGFloat
        /// What to move a centred Text by so its ink lands on `ink`.
        var nudge: CGSize
    }

    private static let face = "InstrumentSerif-Regular"

    /// The word with its ink, not its line box, in the middle of the square;
    /// in the snow, standing on the bottom where the drift can bury its feet.
    private func word(side: CGFloat) -> Word {
        func line(_ size: CGFloat) -> (CTLine, UIFont) {
            let font = UIFont(name: Self.face, size: size) ?? .systemFont(ofSize: size)
            return (CTLineCreateWithAttributedString(NSAttributedString(string: "haze", attributes: [.font: font])), font)
        }
        let size = 100 * side * number("hazeIconWidth", 0.66)
            / CTLineGetBoundsWithOptions(line(100).0, .useGlyphPathBounds).width
        let (l, font) = line(size)
        let box = CTLineGetBoundsWithOptions(l, .useGlyphPathBounds)       // baseline at 0, y up
        let advance = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
        let left = (side - box.width) / 2
        // (`-hazeIconFoot 0.95` stands the word on the bottom instead, for a buried one.)
        let top = UserDefaults.standard.object(forKey: "hazeIconFoot") != nil
            ? side * number("hazeIconFoot", 0.955) - box.height
            : (side - box.height) / 2 + side * number("hazeIconDrop", 0)
        var letters: [CGRect] = []
        for run in CTLineGetGlyphRuns(l) as! [CTRun] {
            let n = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n)
            var boxes = [CGRect](repeating: .zero, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &at)
            CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs, &boxes, n)
            for i in 0..<n {
                letters.append(CGRect(x: left + at[i].x + boxes[i].minX - box.minX,
                                      y: top + box.maxY - boxes[i].maxY,
                                      width: boxes[i].width, height: boxes[i].height))
            }
        }
        // A centred Text puts its line box in the middle; this is how far its ink is from `ink`.
        let centredLeft = side / 2 - advance / 2 + box.minX
        let centredTop = side / 2 - (font.ascender - font.descender) / 2 + (font.ascender - box.maxY)
        return Word(size: size, ink: CGRect(x: left, y: top, width: box.width, height: box.height),
                    letters: letters, xHeightTop: top + box.maxY - font.xHeight,
                    nudge: CGSize(width: left - centredLeft, height: top - centredTop))
    }

    private func wordmark(side: CGFloat) -> some View {
        let w = word(side: side)
        return Text("haze")
            .font(.custom(Self.face, fixedSize: w.size))
            .foregroundStyle(.white)
            .fixedSize()
            .shadow(color: .black.opacity(number("hazeIconShadow", 0.16)), radius: side * 0.03, y: side * 0.004)
            .offset(w.nudge)
    }

    /// What the snow lands on, in the snow layer's own (smaller) points: a
    /// floor just under the square, and the top of each letter.
    private func ledges(side: CGFloat, k: CGFloat) -> [CGRect] {
        let w = word(side: side)
        var out = [CGRect(x: -80, y: side / k - number("hazeIconFloor", 3), width: side / k + 160, height: 200)]
        // (`-hazeIconCaps 1` gives the letters snow of their own.)
        guard w.letters.count == 4, number("hazeIconCaps", 0) > 0 else { return out }
        let h = w.letters[0]
        var tops = [CGRect(x: h.minX, y: h.minY, width: h.width * 0.36, height: 0),                     // the h's stem
                    CGRect(x: h.minX + h.width * 0.42, y: w.xHeightTop, width: h.width * 0.58, height: 0)] // and its arch
        tops += w.letters.dropFirst().map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: 0) }
        // Each as tall as two thirds of its width: the sim rounds such a
        // shape's top about as much as a letter's, and caps it rather than drifts it.
        let inset = number("hazeIconLedge", 0)
        out += tops.map { CGRect(x: $0.minX / k, y: ($0.minY + inset) / k,
                                 width: $0.width / k, height: $0.width / k * 0.66) }
        return out
    }

    var body: some View {
        let side = 1024 / displayScale
        let scene = self.scene
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            ZStack {
                if number("hazeIconCloud", 0) > 0 {
                    Color.black
                } else {
                    SkyBackground(condition: current.condition, now: now, sunrise: sunrise, sunset: sunset, bare: true)
                    // A little of the app's scrim, so the word holds over a bright cloud.
                    Color.black.opacity(number("hazeIconScrim", 0.08))
                }
                FrameTimeline(fast: scene.hasFall) { date in
                    let t = date.timeIntervalSince(SkyWeatherLayer.epoch) + 40
                    SkyWeatherLayer(frame: SkyStage.Frame(scene: scene,
                                                          travelX: scene.driftX * t,
                                                          travelY: scene.driftY * t,
                                                          push: scene.slant * t),
                                    date: date, still: false)
                }
                // (`-hazeIconWord 0`: the sky alone, for an icon built in layers.)
                if number("hazeIconWord", 1) > 0 { wordmark(side: side) }
                if scene.hasFall {
                    // The app's own snow, falling in a smaller room so the
                    // flakes and the drift read at the size of an icon. It
                    // lands on a floor just under the square's bottom edge,
                    // so the drift lies along the icon's own rounded foot.
                    let k = number("hazeIconSnowScale", 2)
                    // On the letters, heaped deeper than life so it can be seen.
                    if number("hazeIconCaps", 0) > 0 {
                        PrecipitationOverlay(scene: scene, sim: capSim, colliders: caps, drawsFront: true)
                            .frame(width: side / k, height: side / k)
                            .scaleEffect(k, anchor: .topLeading)
                            .frame(width: side, height: side, alignment: .topLeading)
                    }
                    // And along the foot, in front of them.
                    PrecipitationOverlay(scene: scene, sim: sim, colliders: floor, drawsFront: true)
                        .frame(width: side / k, height: side / k)
                        .scaleEffect(k, anchor: .topLeading)
                        .frame(width: side, height: side, alignment: .topLeading)
                        .overlay(alignment: .bottom) {
                            // Under the floor it is snow all the way down.
                            Color(red: 0.74, green: 0.82, blue: 0.95)
                                .frame(height: number("hazeIconFloor", 3) * k - 1)
                        }
                        .distortionEffect(ShaderLibrary.iconBowl(.boundingRect,
                                                                 .float(side * number("hazeIconCorner", 0.225)),
                                                                 .float(side - number("hazeIconFloor", 3) * k)),
                                          maxSampleOffset: CGSize(width: 0, height: side))
                        .onAppear {
                            capSim.heap = number("hazeIconHeap", 2.2)
                            sim.heap = number("hazeIconDrift", 1)
                            let all = ledges(side: side, k: k)
                            floor.rects[UUID()] = all[0].offsetBy(dx: 0, dy: 200)
                            for ledge in all.dropFirst() { caps.rects[UUID()] = ledge.offsetBy(dx: 0, dy: 200) }
                        }
                }
            }
            .frame(width: side, height: side)
            // `-hazeIconMask 1`: the home screen's own corners, to check a shot against.
            .clipShape(RoundedRectangle(cornerRadius: number("hazeIconMask", 0) > 0 ? side * 0.2237 : 0,
                                        style: .continuous))
            .padding(.top, 200)
        }
        .ignoresSafeArea()
        .statusBarHidden()
    }
}
#endif
