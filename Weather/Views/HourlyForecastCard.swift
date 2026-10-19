//
//  HourlyForecastCard.swift
//  Weather
//
//  Scrolling 24-hour strip with condition symbols, precip chance, and temps.
//

import SwiftUI

struct HourlyForecastCard: View {
    let bundle: WeatherBundle

    private var hours: [HourPoint] { bundle.upcomingHours }

    var body: some View {
        // "Now" is the hero's own reading (the station's, in the US), not the
        // forecast for the top of the hour, so the two never disagree.
        let current = bundle.current
        GlassCard {
            VStack(alignment: .leading, spacing: 18) {
                CardLabel(systemImage: "clock", title: "Hourly Forecast")

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 22) {
                        ForEach(Array(hours.enumerated()), id: \.element.id) { index, hour in
                            HourColumn(hour: hour,
                                       timezone: bundle.timezone,
                                       now: index == 0 ? current : nil)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                // One soft tick per hour column gliding by (42pt min + 22 gap).
                .scrollTickHaptics(every: 64)
                .horizontalFadeEdges()
            }
        }
    }
}

private struct HourColumn: View {
    let hour: HourPoint
    let timezone: TimeZone
    /// The current reading, for the first column; nil for the hours after.
    let now: CurrentWeather?

    private var isNow: Bool { now != nil }
    private var condition: WeatherCondition { now?.condition ?? hour.condition }
    private var temperature: Double { now?.temperature ?? hour.temperature }

    var body: some View {
        VStack(spacing: 10) {
            Text(isNow ? "Now" : Fmt.hour(hour.date, timezone: timezone))
                .font(.serif(.subheadline, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))

            Image(systemName: condition.symbolName)
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 22))
                .frame(height: 26)

            if hour.precipitationProbability >= 10 {
                Text(Fmt.percent(hour.precipitationProbability))
                    .font(.serif(size: 13, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x9FD6FF))
            } else {
                Text(" ")
                    .font(.serif(size: 13, weight: .semibold))
            }

            Text(Fmt.tempDegree(temperature))
                .font(.serif(.title3))
                .foregroundStyle(.white)
        }
        .frame(minWidth: 42)
        // One VoiceOver stop per hour, with every value in context, not four
        // floating fragments ("3PM", a symbol, "30%", "72°") per column.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [isNow ? "Now" : Fmt.hour(hour.date, timezone: timezone),
                     condition.description]
        if hour.precipitationProbability >= 10 {
            parts.append("\(Fmt.percent(hour.precipitationProbability)) chance of precipitation")
        }
        parts.append(Fmt.tempDegree(temperature))
        return parts.joined(separator: ", ")
    }
}
