//
//  SkyWeatherLayer.swift
//  Weather
//
//  Rendered weather over the sky gradient: drifting, sunlit cloud, fog,
//  lightning and the far rain or snow, drawn by the `skyWeather` shader
//  (SkyWeather.metal) from a SkyScene. The gradient still sets the mood; this
//  puts the actual sky in it.
//
//  The sky never cuts. When the weather turns, the hour moves on or another
//  place is chosen, every amount and colour eases to the new reading the way
//  a time-lapse would show it: the same cloud thickening, rain coming on,
//  light warming. Another place has another sky, so going there is a flight:
//  the cloud rushes past and gives way to the other's while the hour swings
//  from one place's to the other's.
//
//  It also draws the stars. The sun and moon are only ever a glow (drawn by
//  SkyBackground), never a disc. Reduce Motion and Low Power Mode hold the clouds still and drop everything
//  that only reads when it moves.
//

import SwiftUI

struct SkyWeatherLayer: View {
    let frame: SkyStage.Frame
    let date: Date
    let still: Bool

    /// One clock for every sky in the app, so nothing jumps when a view is
    /// rebuilt.
    static let epoch = Date()

    /// How bright the lightning is at `date`, 0 between strikes: the shader's
    /// own timing (SkyWeather.metal, "Sheet lightning timing"), sum for sum,
    /// so what stands in front of the sky can be lit by the same flash.
    static func flash(storm: Double, at date: Date) -> Double {
        guard storm > 0 else { return 0 }
        let time = Float(date.timeIntervalSince(epoch) + 40)
        let slot = (time / 7).rounded(.down)
        func fract(_ v: Float) -> Float { v - v.rounded(.down) }
        let ft = time - slot * 7 - fract(slot * 0.61803) * 4
        guard ft >= 0, fract(slot * 0.38197 + 0.25) >= 0.35 else { return 0 }
        let glow = exp(-ft * 7) + (ft >= 0.18 ? 0.6 * exp(-(ft - 0.18) * 10) : 0)
        return storm * Double(glow)
    }

    /// Whether the weather should hold still.
    static var isStill: Bool {
        UIPrefs.shared.reduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// The sky behind the fall as it was last drawn. Cloud only drifts, so
    /// it is redrawn thirty times a second at most (every frame while
    /// lightning is going off in it or it is giving way to another place's)
    /// and kept as a picture in between; only the rain or snow in front
    /// is drawn every frame the display has.
    private final class Held {
        var frame: SkyStage.Frame?
        var time = 0.0
        var stamp = Date.distantPast
    }
    @State private var held = Held()
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let time = still ? 40 : date.timeIntervalSince(Self.epoch) + 40
        let urgent = still || frame.leaving != nil
            || Self.flash(storm: frame.scene?.storm ?? 0, at: date) > 0.003
        let age = date.timeIntervalSince(held.stamp)
        if urgent || held.frame == nil || age >= 0.030 || age < 0 {
            held.frame = frame; held.time = time; held.stamp = date
        }
        let back = held.frame ?? frame
        return ZStack {
            ZStack {
                if let leaving = back.leaving {
                    sky(leaving, frame: back, time: held.time).opacity(1 - back.arrival)
                }
                if let scene = back.scene {
                    sky(scene, frame: back, time: held.time).opacity(back.leaving == nil ? 1 : back.arrival)
                }
            }
            .drawingGroup()
            if let scene = frame.scene, !still,
               scene.rain > 0.001 || scene.snow > 0.001 {
                // On a 3x screen the fall is drawn at 2x and scaled up: it is
                // soft, moving and faint, and the pixels saved are what lets
                // it run at the display's full rate.
                let k: CGFloat = displayScale >= 3 ? 1.5 : 1
                GeometryReader { geo in
                    Rectangle()
                        .fill(.white)
                        .colorEffect(ShaderLibrary.skyFall(
                            .boundingRect,
                            .float(k),
                            .float(time),
                            .color(Color(hex: scene.lit)),
                            .float(scene.rain),
                            .float(scene.snow),
                            .float2(scene.slant, frame.push)
                        ))
                        .frame(width: geo.size.width / k, height: geo.size.height / k)
                        .drawingGroup()
                        .scaleEffect(k, anchor: .topLeading)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func sky(_ scene: SkyScene, frame: SkyStage.Frame, time: Double) -> some View {
        Rectangle()
            .fill(.white)
            .colorEffect(ShaderLibrary.skyWeather(
                .boundingRect,
                .float(time),
                .float(scene.coverage),
                .float(scene.horizon),
                .float(scene.cloudOpacity),
                .float(scene.cirrus),
                .float4(scene.seedX, scene.seedY, scene.cloudScale, scene.softness),
                .float2(scene.lightX, scene.lightY),
                .color(Color(hex: scene.lit)),
                .color(Color(hex: scene.shade)),
                .float(scene.stars),
                .float(still ? 0 : scene.storm),
                .float(scene.fog),
                .float2(frame.travelX, frame.travelY)
            ))
    }
}

/// The app's main sky, carried from each reading to the next a frame at a
/// time. It outlives the views that draw it, so a page that blanks while the
/// next place loads picks the sky up exactly where it was.
///
/// It also keeps how far the wind has carried the cloud and pushed the snow:
/// summed as it goes, so a change of wind bends the motion from where it is
/// instead of throwing everything across the screen.
final class SkyStage {
    static let shared = SkyStage()

    /// How long the weather takes to turn, and how long the flight to
    /// another place lasts.
    static let turn: Double = 1.6
    static let flight: Double = 1.8

    struct Frame {
        var look = SkyLook()
        /// The weather to draw now, if any.
        var scene: SkyScene?
        /// The last place's cloud on its way out, under the same light and
        /// weather, while the next one's comes in.
        var leaving: SkyScene?
        var arrival: Double = 1
        var travelX: Double = 0
        var travelY: Double = 0
        var push: Double = 0
    }

    private var fromLook = SkyLook(), targetLook: SkyLook?, shownLook = SkyLook()
    private var fromScene: SkyScene?, targetScene: SkyScene?, shownScene: SkyScene?
    private var oldCloud: SkyScene?
    private var start = Date.distantPast
    /// When the flight to another place's cloud began. Its own clock: a
    /// fresher reading landing mid-flight retargets the weather without
    /// sending the two clouds back to the start of their handover.
    private var flightStart = Date.distantPast
    private var duration = SkyStage.turn
    private var last: Date?
    private var travelX = 0.0, travelY = 0.0, push = 0.0

    func frame(look: SkyLook, scene: SkyScene?, hold: Bool, at date: Date, still: Bool) -> Frame {
        // Nothing new to show: stay on what there is.
        let look = hold && targetLook != nil ? targetLook! : look
        let scene = hold && targetLook != nil ? targetScene : scene

        if still || targetLook == nil {
            // The first sky, or no motion: it simply stands there.
            targetLook = look; fromLook = look; shownLook = look
            targetScene = scene; fromScene = scene; shownScene = scene
            oldCloud = nil
            let s = scene ?? SkyScene()
            travelX = s.driftX * 40; travelY = s.driftY * 40; push = s.slant * 40
            last = date
            return Frame(look: look, scene: scene, travelX: travelX, travelY: travelY, push: push)
        }
        if look != targetLook || scene != targetScene {
            fromLook = shownLook
            if let scene, let shown = shownScene {
                fromScene = shown
                let flying = !shown.sharesCloud(with: scene)
                if flying { oldCloud = shown; flightStart = date }
                duration = flying || oldCloud != nil ? Self.flight : Self.turn
            } else {
                // The weather layer switched on or off: nothing to turn from.
                fromScene = scene
                oldCloud = nil
                duration = Self.turn
            }
            targetLook = look
            targetScene = scene
            start = date
        }

        let x = min(max(date.timeIntervalSince(start) / duration, 0), 1)
        let t = x * x * x * (x * (6 * x - 15) + 10)
        shownLook = fromLook.blended(to: look, t)
        if let from = fromScene, let target = targetScene {
            shownScene = from.blended(to: target, t, keepingCloudOf: target)
        } else {
            shownScene = targetScene
        }

        // How far through the flight, if one is under way.
        let fx = min(max(date.timeIntervalSince(flightStart) / Self.flight, 0), 1)
        let arrival = fx * fx * fx * (fx * (6 * fx - 15) + 10)

        // A gap (the app in the background) moves nothing.
        let dt = last.map { min(max(date.timeIntervalSince($0), 0), 0.1) } ?? 0
        last = date
        if let shown = shownScene {
            // On a flight the ground speed is the wind's a hundred times
            // over, fastest midway: the sky streams past and settles.
            let rush = oldCloud == nil ? 0 : 5.6 * pow(sin(.pi * fx), 2)
            travelX += (shown.driftX + rush) * dt
            travelY += (shown.driftY + rush * 0.22) * dt
            push += shown.slant * dt
        }

        var frame = Frame(look: shownLook, scene: shownScene, arrival: arrival,
                          travelX: travelX, travelY: travelY, push: push)
        if let oldCloud, let shown = shownScene, fx < 1 {
            frame.leaving = shown.blended(to: shown, 0, keepingCloudOf: oldCloud)
        } else {
            oldCloud = nil
        }
        return frame
    }
}
