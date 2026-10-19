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
    }
}

struct MenuBarPanel: View {
    let viewModel: WeatherViewModel

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // Redrawn each minute, so a panel left open (or a page that has aged
        // past the fetch) reads "now" by the page's rule rather than freezing.
        TimelineView(.everyMinute) { context in
            panel(now: context.date)
        }
        .frame(width: 340)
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

    @ViewBuilder
    private func panel(now: Date) -> some View {
        ZStack {
            if let bundle = viewModel.bundle {
                let current = bundle.currentReading(at: now)
                SkyBackground(condition: current.condition,
                              now: now,
                              sunrise: bundle.today?.sunrise,
                              sunset: bundle.today?.sunset)
                content(bundle, current: current)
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

    private func content(_ bundle: WeatherBundle, current: CurrentWeather) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.longDate(current.date, timezone: bundle.timezone))
                    .font(.serif(.caption, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                Text(bundle.place.name)
                    .font(.serif(.title2, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(Fmt.tempDegree(current.temperature))
                    .font(.displaySerif(size: 58))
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

            if !viewModel.briefText.isEmpty {
                Text(viewModel.briefText)
                    .font(.serif(.footnote, italic: true))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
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
                            .foregroundStyle(.white.opacity(0.75))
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
            .padding(.vertical, 10)
            .overlay(alignment: .top) { hairline }
            .overlay(alignment: .bottom) { hairline }

            HStack {
                Button("Open Haze") {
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
                }
                .keyboardShortcut(.defaultAction)
                Spacer()
                Button("Refresh") {
                    Task { await viewModel.refresh(userInitiated: true) }
                }
                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .keyboardShortcut("q")
            }
            .font(.serif(.footnote, weight: .medium))
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.9))
        }
        .padding(20)
    }

    private var hairline: some View {
        Rectangle()
            .fill(.white.opacity(0.18))
            .frame(height: 0.6)
    }
}
