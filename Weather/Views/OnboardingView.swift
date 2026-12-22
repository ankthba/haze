//
//  OnboardingView.swift
//  Weather
//
//  The introduction, four pages on one live sky: the name, with the weather
//  turning behind it; how the forecast should be set; how it should sound;
//  and where to begin. Type is flush left and rules divide it, as on the
//  What's New page.
//

import SwiftUI

struct OnboardingView: View {
    @Bindable var viewModel: WeatherViewModel
    var onUseLocation: () async -> Void
    var onChooseCity: () -> Void
    /// True when a city is to be chosen rather than the location followed.
    var onFinish: (_ keepingToCities: Bool) -> Void

    @Bindable private var prefs = UIPrefs.shared
    @State private var page = Page.cover
    @State private var coverWeather = SampleWeather.sunset
    @State private var revealed = false
    @State private var requestingLocation = false

    /// Asked and refused. The system won't ask twice, so the page has to say so.
    private var isLocationOff: Bool { viewModel.locationManager.isDenied }

    private static var locationSettings: URL? {
        #if os(macOS)
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
        #else
        URL(string: UIApplication.openSettingsURLString)
        #endif
    }

    @Environment(\.openURL) private var openURL

    private enum Page: Int { case cover, reading, voice, place }

    private var weather: SampleWeather {
        switch page {
        case .cover:   coverWeather
        case .reading: .night
        case .voice:   .rain
        case .place:   .sunset
        }
    }

    var body: some View {
        SampleSky(weather: weather) {
            VStack(alignment: .leading, spacing: 0) {
                if page != .cover {
                    Button {
                        turn(by: -1)
                    } label: {
                        Text("Back")
                            .font(.serif(.body))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(requestingLocation)
                }

                Group {
                    switch page {
                    case .cover:   cover
                    case .reading: sheet { reading }
                    case .voice:   sheet { voice }
                    case .place:   place
                    }
                }
                .transition(.opacity)

                buttons.padding(.top, 18)
            }
            .frame(maxWidth: 460)
            .padding(.horizontal, 26)
            .padding(.top, 10)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Previews the contrast toggle the moment it's flipped.
            .background {
                Color.black.opacity(prefs.increaseContrast ? 0.3 : 0)
                    .ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.4), value: prefs.increaseContrast)
            }
        }
        // Nothing of the app underneath shows while the first sky is drawn.
        .background(Color(hex: 0x0A1230).ignoresSafeArea())
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 30).onEnded { drag in
                guard !requestingLocation,
                      abs(drag.translation.width) > 60,
                      abs(drag.translation.width) > 2 * abs(drag.translation.height) else { return }
                turn(by: drag.translation.width < 0 ? 1 : -1)
            })
        .onAppear {
            Haptics.crescendo()
            withAnimation(prefs.reduceMotion ? nil : .easeOut(duration: 1.1).delay(0.2)) {
                revealed = true
            }
        }
        // The cover's weather turns by itself until the page does.
        .task(id: page) {
            guard page == .cover, !prefs.reduceMotion else { return }
            let turns: [SampleWeather] = [.sunset, .rain, .snow, .night]
            var next = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled else { return }
                next = (next + 1) % turns.count
                coverWeather = turns[next]
            }
        }
    }

    // MARK: - Pages

    private var cover: some View {
        VStack(alignment: .leading, spacing: 2) {
            Spacer(minLength: 0)
            Text("Haze")
                .font(.displaySerif(size: 148))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .padding(.leading, -5)
                .padding(.bottom, -12)
            Text("The forecast, beautifully set.")
                .font(.serif(.title3))
                .foregroundStyle(.white)
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(revealed ? 1 : 0)
    }

    @ViewBuilder
    private var reading: some View {
        title("How do you read the weather?")
        choice("Temperature", $viewModel.temperatureUnit, [(.fahrenheit, "°F"), (.celsius, "°C")])
        choice("Wind", $viewModel.speedUnit, [(.mph, "mph"), (.kmh, "km/h"), (.ms, "m/s")])
        choice("Time", $viewModel.timeFormat,
               [(.system, "Auto"), (.twelveHour, "12-hour"), (.twentyFourHour, "24-hour")])
        choice("Text size", $viewModel.textSize,
               WeatherViewModel.TextSize.allCases.map { ($0, $0.label) })
        toggle("Bold text", $prefs.boldTextOverride, systemOn: prefs.systemBoldText)
        toggle("Increase contrast", $prefs.increaseContrastOverride, systemOn: prefs.systemIncreaseContrast)
        toggle("Reduce motion", $prefs.reduceMotionOverride, systemOn: prefs.systemReduceMotion)
        PageRule()
        footnote
    }

    /// The same forecast written both ways. Nobody can pick a register from
    /// its name alone.
    @ViewBuilder
    private var voice: some View {
        title("Which sounds right?")
        register("Plain", .editorial, whimsy: false)
        register("Whimsical", .whimsical, whimsy: true)
        PageRule()
        footnote
    }

    private var place: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer(minLength: 0)
            title("Where are you?")
            Text(isLocationOff
                 ? "Location is off for Haze. You can turn it on in Settings, or choose a city."
                 : "Haze can follow your location, or keep to the cities you choose.")
                .font(.serif(.title3))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footnote: some View {
        Text("All of this is in Settings too.")
            .font(.serif(.subheadline))
            .foregroundStyle(.white.opacity(0.7))
            .padding(.top, 14)
    }

    // MARK: - Pieces

    /// Sits at the top, and scrolls when the type is set too large to fit.
    private func sheet(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 14)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func title(_ text: String) -> some View {
        Text(text)
            .font(.serif(size: 40, weight: .medium))
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, page == .place ? 0 : 22)
            .accessibilityAddTraits(.isHeader)
    }

    private func choice<Value: Hashable>(_ label: String, _ selection: Binding<Value>,
                                         _ options: [(value: Value, name: String)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PageRule()
            // Side by side, or the words under their label in larger type.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    rowLabel(label)
                    Spacer(minLength: 0)
                    WordChoice(label: label, selection: selection, options: options)
                }
                VStack(alignment: .leading, spacing: 0) {
                    rowLabel(label).padding(.top, 12)
                    WordChoice(label: label, selection: selection, options: options)
                }
            }
        }
    }

    private func rowLabel(_ text: String) -> some View {
        Text(text)
            .font(.serif(.body))
            .foregroundStyle(.white)
            .fixedSize()
            .accessibilityHidden(true)
    }

    /// A device-wide accessibility setting shows as on and locks, the same
    /// treatment as Settings, so the toggle never contradicts what's already
    /// visibly true on this very screen.
    private func toggle(_ label: String, _ isOn: Binding<Bool>, systemOn: Bool) -> some View {
        VStack(spacing: 0) {
            PageRule()
            Toggle(isOn: systemOn ? .constant(true) : isOn) {
                Text(label)
                    .font(.serif(.body))
                    .foregroundStyle(.white)
            }
            .tint(.white.opacity(0.35))
            .sensoryFeedback(.selection, trigger: isOn.wrappedValue)
            .padding(.vertical, 9)
            .disabled(systemOn)
        }
    }

    private func register(_ name: String, _ voice: Voice, whimsy: Bool) -> some View {
        let isChosen = viewModel.whimsyEnabled == whimsy
        return Button {
            guard !isChosen else { return }
            Haptics.selection()
            withAnimation(.easeInOut(duration: 0.25)) { viewModel.whimsyEnabled = whimsy }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                PageRule()
                HStack {
                    Text(name)
                        .font(.serif(.body, weight: isChosen ? .semibold : .regular))
                    Spacer()
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .opacity(isChosen ? 1 : 0)
                }
                .padding(.top, 8)
                Text(voice.specimen)
                    .font(.serif(.title2, italic: true))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 18)
            }
            .foregroundStyle(.white.opacity(isChosen ? 1 : 0.72))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var buttons: some View {
        if page == .place {
            VStack(spacing: 12) {
                PageButton(title: requestingLocation ? "One moment…"
                           : isLocationOff ? "Open Settings" : "Use My Location") {
                    guard !requestingLocation else { return }
                    if isLocationOff {
                        if let url = Self.locationSettings { openURL(url) }
                        return
                    }
                    requestingLocation = true
                    Haptics.arrival()
                    Task {
                        await onUseLocation()
                        requestingLocation = false
                        // Refused: stay, so a city can still be chosen.
                        if !isLocationOff { onFinish(false) }
                    }
                }
                .keyboardShortcut(.defaultAction)
                PageButton(title: "Choose a City", isProminent: false) {
                    Haptics.arrival()
                    onChooseCity()
                    onFinish(true)
                }
                .disabled(requestingLocation)
            }
        } else {
            PageButton(title: "Continue") { turn(by: 1) }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func turn(by step: Int) {
        guard let next = Page(rawValue: page.rawValue + step) else { return }
        Haptics.selection()
        withAnimation(prefs.reduceMotion ? nil : .easeInOut(duration: 0.4)) { page = next }
    }
}
