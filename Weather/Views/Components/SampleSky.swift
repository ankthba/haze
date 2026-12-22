//
//  SampleSky.swift
//  Weather
//
//  A sky with chosen weather in it, for the pages that aren't about a forecast:
//  the intro and What's New. It is the app's own sky, drawn by the same
//  engines, so what they show is what the app does.
//

import SwiftUI

enum SampleWeather: String, CaseIterable, Identifiable {
    case sunset, rain, storm, snow, night

    var id: String { rawValue }
    var name: String { rawValue.capitalized }

    fileprivate var code: Int {
        switch self {
        case .sunset: 2
        case .rain:   63
        case .storm:  95
        case .snow:   75
        case .night:  1
        }
    }
    fileprivate var cloud: Double {
        switch self {
        case .sunset: 55
        case .night:  30
        default:      100
        }
    }
    fileprivate var fall: Double {
        switch self {
        case .rain:  5
        case .storm: 8
        case .snow:  2.4
        default:     0
        }
    }
    /// The hour of a made-up day that runs from six to six.
    fileprivate var hour: Double {
        switch self {
        case .sunset: 17.6
        case .night:  21
        default:      14
        }
    }
}

/// The sky, with the page's content standing in it: glass in the content
/// catches the rain and the snow.
struct SampleSky<Content: View>: View {
    let weather: SampleWeather
    @ViewBuilder var content: Content

    // A sky and a fall of its own: the page underneath keeps its weather.
    @State private var stage = SkyStage()
    @State private var sim = PrecipSim()
    @State private var colliders = PrecipColliders()

    /// One fixed day, so its cloud is always the same well-shaped one.
    private static var day: Date { Date(timeIntervalSinceReferenceDate: 820_454_400) }
    private static func at(_ hour: Double) -> Date { day.addingTimeInterval(hour * 3600) }

    private var scene: SkyScene {
        let now = Self.at(weather.hour)
        let reading = CurrentWeather(
            date: now, temperature: 60, apparentTemperature: 60, code: weather.code,
            isDay: weather.hour < 18, humidity: 60, precipitation: weather.fall,
            cloudCover: weather.cloud, pressure: 1013, windSpeed: 9, windGust: 14,
            windDirection: 250, uvIndex: nil, visibility: nil, dewPoint: nil)
        return SkyScene.make(current: reading, hour: nil, placeID: "sample",
                             speedUnit: .mph, precipInInches: false,
                             now: now, sunrise: Self.at(6), sunset: Self.at(18))
    }

    var body: some View {
        ZStack {
            SkyBackground(condition: WeatherCondition(code: weather.code, isDay: weather.hour < 18),
                          now: Self.at(weather.hour), sunrise: Self.at(6), sunset: Self.at(18),
                          scene: scene, live: true, stage: stage)
            content
                .environment(\.catchesRain, true)
                .environment(\.precipColliders, colliders)
            PrecipitationOverlay(scene: scene, sim: sim, colliders: colliders, drawsFront: true)
                .ignoresSafeArea()
        }
        .colorScheme(.dark)
    }
}

/// A choice set as words in a line: the chosen one is bright, the rest wait.
struct WordChoice<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [(value: Value, name: String)]
    var spacing: CGFloat = 18

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(options, id: \.value) { option in
                let isChosen = option.value == selection
                Button {
                    guard !isChosen else { return }
                    Haptics.selection()
                    selection = option.value
                } label: {
                    Text(option.name)
                        .font(.serif(.body, weight: isChosen ? .semibold : .regular))
                        .foregroundStyle(.white.opacity(isChosen ? 1 : 0.72))
                        .lineLimit(1)
                        .fixedSize()
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(.white).frame(height: 1)
                                .offset(y: 3)
                                .opacity(isChosen ? 1 : 0)
                        }
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// The one button at the foot of those pages.
struct PageButton: View {
    let title: String
    var isProminent = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.serif(.body, weight: isProminent ? .semibold : .medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .hazeGlass(Capsule(), frost: isProminent ? 0.28 : 0.10, interactive: true,
                           tint: isProminent ? .white.opacity(0.18) : nil)
        }
        .buttonStyle(.plain)
    }
}

struct PageRule: View {
    var body: some View {
        Rectangle().fill(.white.opacity(0.22)).frame(height: 0.6)
    }
}
