//
//  FullFrameRate.swift
//  Weather
//
//  A timeline that can run at the display's full rate. On a ProMotion iPhone
//  SwiftUI's own `TimelineView(.animation)` ticks at 60 whatever is on
//  screen; rain, snow and a turning sky want every frame there is. So on iOS
//  the clock is a display link that asks for 120 while `fast` holds and for
//  thirty otherwise, and stops when paused or off screen. Elsewhere it is the
//  ordinary timeline.
//

import SwiftUI

#if os(iOS)
import QuartzCore

@Observable final class FrameClock: NSObject {
    private(set) var date = Date()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var base: (date: Date, stamp: CFTimeInterval)?

    func run(fast: Bool, paused: Bool) {
        if paused { stop(); return }
        if link == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        link?.preferredFrameRateRange = fast
            ? CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            : CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
    }

    func stop() {
        link?.invalidate()
        link = nil
        base = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        // The time the frame will be shown, not the time this happens to run:
        // motion stays even when a callback comes late.
        if base == nil { base = (Date(), link.timestamp) }
        if let base { date = base.date.addingTimeInterval(link.targetTimestamp - base.stamp) }
    }
}
#endif

/// Redraws `content` as time passes: every frame the display has while
/// `fast`, about thirty a second otherwise, not at all while `paused`.
struct FrameTimeline<Content: View>: View {
    var fast: Bool
    var paused = false
    @ViewBuilder var content: (Date) -> Content

    #if os(iOS)
    @State private var clock = FrameClock()

    var body: some View {
        Ticking(clock: clock, content: content)
            .onChange(of: [fast, paused], initial: true) { clock.run(fast: fast, paused: paused) }
            .onAppear { clock.run(fast: fast, paused: paused) }
            .onDisappear { clock.stop() }
    }

    /// Its own view, so a tick redraws this and nothing around it.
    private struct Ticking: View {
        let clock: FrameClock
        let content: (Date) -> Content
        var body: some View { content(clock.date) }
    }
    #else
    var body: some View {
        // Sixty is plenty on a Mac, where a frame redraws a whole window
        // and the fans answer for every one of them.
        TimelineView(.animation(minimumInterval: fast ? 1.0 / 60.0 : 1.0 / 30.0, paused: paused)) { context in
            content(context.date)
        }
    }
    #endif
}

private struct WeatherPausedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Nobody can see this sky just now (its window is covered, minimised or
    /// closed): the weather holds still and costs nothing until it shows.
    var weatherPaused: Bool {
        get { self[WeatherPausedKey.self] }
        set { self[WeatherPausedKey.self] = newValue }
    }
}

#if os(macOS)
import AppKit

/// Reports whether the window this sits in can be seen at all.
private struct WindowSight: NSViewRepresentable {
    @Binding var visible: Bool

    final class Probe: NSView {
        var report: (Bool) -> Void = { _ in }
        private var watching: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let watching { NotificationCenter.default.removeObserver(watching) }
            watching = nil
            guard let window else { report(false); return }
            watching = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in self?.tell() }
            tell()
        }

        private func tell() {
            report(window?.occlusionState.contains(.visible) ?? false)
        }

        deinit {
            if let watching { NotificationCenter.default.removeObserver(watching) }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.report = { seen in
            DispatchQueue.main.async { if visible != seen { visible = seen } }
        }
        return probe
    }

    func updateNSView(_ view: Probe, context: Context) {}
}

private struct PausesWeatherWhenHidden: ViewModifier {
    @State private var visible = true

    func body(content: Content) -> some View {
        content
            .environment(\.weatherPaused, !visible)
            .background(WindowSight(visible: $visible).frame(width: 0, height: 0))
    }
}
#endif

extension View {
    /// On the Mac, stops the sky and the precipitation in this window while
    /// the window cannot be seen. Nothing elsewhere: an iPhone app off screen
    /// is not running.
    @ViewBuilder func pausesWeatherWhenHidden() -> some View {
        #if os(macOS)
        modifier(PausesWeatherWhenHidden())
        #else
        self
        #endif
    }
}
