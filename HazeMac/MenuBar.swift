//
//  MenuBar.swift
//  HazeMac
//
//  The temperature in the menu bar, and the small page that drops from it: the
//  place, the reading, today's range, the brief, and the next few hours. Enough
//  to answer "do I need a coat" without switching apps.
//

import SwiftUI
import AppKit

/// The menu bar's number is the page's: the same reading by the same rule
/// (`WeatherBundle.current`), kept fresh by the app-lifetime refresh clock so
/// it goes on tracking the weather after the window is closed.
struct MenuBarLabel: View {
    let viewModel: WeatherViewModel

    var body: some View {
        Group {
            if let bundle = viewModel.bundle {
                let current = bundle.current
                Label(Fmt.tempDegree(current.temperature),
                      systemImage: current.condition.symbolName)
            } else {
                Label("haze°", systemImage: "cloud.sun")
            }
        }
        // The label lives as long as the app; so does the clock it starts.
        .task { RefreshClock.start(viewModel) }
        #if DEBUG
        // `-hazePanelWindow`: the panel in an ordinary window, to look at it
        // without a click on the menu bar.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-hazePanelWindow") else { return }
            let window = NSWindow(contentRect: NSRect(x: 200, y: 300, width: 340, height: 420),
                                  styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Panel"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MenuBarPanel(viewModel: viewModel))
            window.orderFront(nil)
        }
        #endif
    }
}

struct MenuBarPanel: View {
    let viewModel: WeatherViewModel

    @Environment(\.openWindow) private var openWindow
    /// The panel's own fall: its rain and snow land on its own glass, apart
    /// from the window's.
    @State private var sim = PrecipSim()
    @State private var colliders = PrecipColliders()

    var body: some View {
        // Redrawn each minute, so a panel left open (or a page that has aged
        // past the fetch) reads "now" by the page's rule rather than freezing.
        TimelineView(.everyMinute) { context in
            panel(now: context.date)
        }
        .frame(width: 340)
        .pausesWeatherWhenHidden()
        .colorScheme(.dark)
        .onAppear(perform: refreshIfStale)
    }

    /// Opening the panel is a request to know the weather now: a page older
    /// than the refresh interval is brought up to date behind it.
    private func refreshIfStale() {
        guard let fetchedAt = viewModel.bundle?.fetchedAt,
              Date().timeIntervalSince(fetchedAt) > Double(viewModel.refreshMinutes) * 60 else { return }
        Task { await viewModel.refresh() }
    }

    /// The page's own sky for this reading: the same cloud over the same
    /// place, so the panel and the window never show two different days.
    private func skyScene(_ bundle: WeatherBundle, now: Date) -> SkyScene? {
        guard UIPrefs.shared.dynamicWeather else { return nil }
        return SkyScene.make(
            current: bundle.currentReading(at: now),
            hour: bundle.hourly.last { $0.date <= now },
            placeID: bundle.place.id,
            speedUnit: viewModel.speedUnit,
            precipInInches: viewModel.precipUnit.apiValue(temperatureUnit: viewModel.temperatureUnit) == "inch",
            now: now, sunrise: bundle.today?.sunrise, sunset: bundle.today?.sunset)
    }

    @ViewBuilder
    private func panel(now: Date) -> some View {
        ZStack {
            if let bundle = viewModel.bundle {
                let current = bundle.currentReading(at: now)
                SkyBackground(condition: current.condition,
                              now: now,
                              sunrise: bundle.today?.sunrise,
                              sunset: bundle.today?.sunset)
                if let scene = skyScene(bundle, now: now) {
                    PanelSky(scene: scene)
                    // Type keeps its contrast over a bright cloud.
                    LinearGradient(colors: [.black.opacity(0.10), .black.opacity(0.26)],
                                   startPoint: .top, endPoint: .bottom)
                }
                content(bundle, current: current)
                    .environment(\.catchesRain, true)
                    .environment(\.precipColliders, colliders)
                if let scene = skyScene(bundle, now: now) {
                    PrecipitationOverlay(scene: scene, sim: sim, colliders: colliders, drawsFront: true)
                }
            } else {
                LinearGradient(colors: [Color(hex: 0x3D86E6), Color(hex: 0xBCD7F1)],
                               startPoint: .top, endPoint: .bottom)
                VStack(spacing: 14) {
                    Text("Gathering the skies…")
                        .font(.serif(.body, italic: true))
                        .foregroundStyle(.white.opacity(0.85))
                    HazeSpinner(size: 34, ink: .white.opacity(0.8))
                }
                .padding(28)
            }
        }
    }

    /// What is about to fall, when something is; the day's brief otherwise.
    private func line(_ bundle: WeatherBundle) -> (symbol: String?, text: String)? {
        if let sentence = viewModel.nowcast?.sentence(timezone: bundle.timezone, voice: viewModel.voice,
                                                      snow: bundle.current.condition.isSnowy) {
            return (bundle.current.condition.isSnowy ? "snowflake" : "umbrella.fill", sentence)
        }
        return viewModel.briefText.isEmpty ? nil : (nil, viewModel.briefText)
    }

    private func content(_ bundle: WeatherBundle, current: CurrentWeather) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Fmt.longDate(current.date, timezone: bundle.timezone))
                        .font(.serif(.caption, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                    Text(bundle.place.name)
                        .font(.serif(.title2, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                round("arrow.clockwise", "Refresh") {
                    Task { await viewModel.refresh(userInitiated: true) }
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(Fmt.tempDegree(current.temperature))
                    .font(.displaySerif(size: 64))
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 3) {
                    Text(current.condition.description)
                        .font(.serif(.callout, italic: true))
                        .foregroundStyle(.white.opacity(0.95))
                    HStack(spacing: 10) {
                        Label(Fmt.tempDegree(bundle.today?.tempMax ?? current.temperature),
                              systemImage: "arrow.up")
                        Label(Fmt.tempDegree(bundle.today?.tempMin ?? current.temperature),
                              systemImage: "arrow.down")
                    }
                    .font(.serif(.footnote))
                    .foregroundStyle(.white.opacity(0.85))
                }
            }

            if let alert = bundle.alerts?.first(where: \.isUrgent) ?? bundle.alerts?.first {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(alert.isUrgent ? Color(hex: 0xFF7A6B) : Color(hex: 0xF5C46B))
                    Text(alert.event)
                        .font(.serif(.footnote, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .hazeGlass(Capsule())
                .unlessLiquidGlass { $0.clipShape(Capsule()) }
                .accessibilityElement(children: .combine)
            }

            if let line = line(bundle) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if let symbol = line.symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    Text(line.text)
                        .font(.serif(.footnote, italic: true))
                        .foregroundStyle(.white.opacity(0.86))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 0) {
                ForEach(Array(bundle.upcomingHours.prefix(6).enumerated()), id: \.element.id) { index, hour in
                    // The column marked "Now" says what the big number says,
                    // rather than the forecast for the top of the hour beside it.
                    let isNow = index == 0
                    let symbol = isNow ? current.condition.symbolName : hour.condition.symbolName
                    let temperature = Fmt.tempDegree(isNow ? current.temperature : hour.temperature)
                    let label = isNow ? "Now" : Fmt.hour(hour.date, timezone: bundle.timezone)
                    VStack(spacing: 6) {
                        Text(label)
                            .font(.serif(.caption2, weight: .semibold))
                            .foregroundStyle(.white.opacity(isNow ? 1 : 0.75))
                        Image(systemName: symbol)
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 16))
                            .frame(height: 20)
                        Text(temperature)
                            .font(.serif(.subheadline))
                            .foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(label), \(isNow ? current.condition.description : hour.condition.description), \(temperature)")
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 6)
            .hazeGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .unlessLiquidGlass { $0.clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)) }

            HStack(spacing: 10) {
                Button {
                    NSApp.activate()
                    // The page is one window: an open one (minimised, or
                    // behind other apps) comes forward, and a new one opens
                    // only when there's none.
                    if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.contentView != nil }) {
                        if window.isMiniaturized { window.deminiaturize(nil) }
                        window.makeKeyAndOrderFront(nil)
                    } else {
                        openWindow(id: MacWindows.mainWindowID)
                    }
                } label: {
                    Text("Open Haze")
                        .font(.serif(.footnote, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .hazeGlass(Capsule(), interactive: true)
                        .unlessLiquidGlass { $0.clipShape(Capsule()) }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)

                round("power", "Quit Haze") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(20)
    }

    /// A small round glass button, like the page's own.
    private func round(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .hazeGlass(Circle(), interactive: true)
                .unlessLiquidGlass { $0.clipShape(Circle()) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
    }
}

/// The rendered sky behind the panel, standing on its own: the window's is
/// carried by SkyStage, and two views driving that one stage would pull it
/// back and forth. Still while the panel is shut.
private struct PanelSky: View {
    let scene: SkyScene
    @Environment(\.weatherPaused) private var weatherPaused

    var body: some View {
        let still = SkyWeatherLayer.isStill
        FrameTimeline(fast: scene.hasFall || scene.storm > 0, paused: still || weatherPaused) { date in
            let t = date.timeIntervalSince(SkyWeatherLayer.epoch) + 40
            SkyWeatherLayer(frame: SkyStage.Frame(scene: scene,
                                                  travelX: scene.driftX * t,
                                                  travelY: scene.driftY * t,
                                                  push: scene.slant * t),
                            date: date, still: still)
        }
    }
}
