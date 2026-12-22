//
//  LoadingPage.swift
//  Weather
//
//  The forecast page before its forecast. The city, the date and whether the
//  sun is up there are known without asking anyone, so they are set where the
//  page will set them, and the sun crosses in the space the temperature is
//  about to take. When the numbers land, nothing moves.
//

import SwiftUI

/// The sky over a place by the sun alone, until its weather is known.
struct LoadingSky: View {
    let place: Place?

    var body: some View {
        let now = Date()
        let sun = Self.sun(at: now, over: place)
        SkyBackground(condition: WeatherCondition(code: 0, isDay: sun.isUp),
                      now: now, sunrise: sun.rise, sunset: sun.set)
    }

    /// Today's rise and set, near enough to colour a sky by. Where the sun
    /// doesn't cross the horizon in the day around now, both are nil.
    static func sun(at now: Date, over place: Place?) -> (isUp: Bool, rise: Date?, set: Date?) {
        guard let place else {
            let hour = Calendar.current.component(.hour, from: now)
            return ((6..<18).contains(hour), nil, nil)
        }
        func height(_ date: Date) -> Double {
            SunPosition.elevation(date: date, latitude: place.latitude, longitude: place.longitude)
        }
        let isUp = height(now) > 0
        let step: TimeInterval = 10 * 60
        /// The nearest crossing going back (-1) or on (1) from now.
        func crossing(_ way: Double) -> Date? {
            for i in 1...144 {
                let date = now.addingTimeInterval(way * step * Double(i))
                if (height(date) > 0) != isUp { return date }
            }
            return nil
        }
        if isUp { return (true, crossing(-1), crossing(1)) }
        // By night the page's day runs from its own rise to its own set: the
        // coming ones before dawn, the ones just past after dusk.
        guard let before = crossing(-1), let after = crossing(1) else { return (false, nil, nil) }
        let isEvening = now.timeIntervalSince(before) < after.timeIntervalSince(now)
        let day = 24 * 3600.0
        return isEvening ? (false, after.addingTimeInterval(-day), before)
                         : (false, after, before.addingTimeInterval(day))
    }
}

/// The hero as it stands while the forecast is on its way.
struct LoadingHero: View {
    /// Nil while the device is still working out where it is.
    let place: Place?

    @State private var showsSun = false
    @State private var isSlow = false

    var body: some View {
        VStack(spacing: 6) {
            Text(place.map { Fmt.longDate(Date(), timezone: timezone(of: $0)) } ?? " ")
                .font(.serif(.footnote, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))

            Text(place?.name ?? "Haze")
                .serifDisplay(36, weight: .medium)
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            if let subtitle = place?.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.serif(.subheadline, italic: true))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }

            // Exactly the numeral's room, so the page opens in place.
            Text("0")
                .font(.displaySerif(size: 104))
                .hidden()
                .overlay {
                    HazeSpinner(size: 104, ink: .white.opacity(0.85))
                        .fixedSize()
                        .opacity(showsSun ? 1 : 0)
                }

            Text("Taking longer than usual")
                .font(.serif(.title3, italic: true))
                .foregroundStyle(.white.opacity(0.95))
                .opacity(isSlow ? 1 : 0)
                .accessibilityHidden(!isSlow)
        }
        .skyReadable()
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(place.map { "Loading the forecast for \($0.name)" } ?? "Finding your location")
        .task {
            // A quick answer never shows a wait at all.
            try? await Task.sleep(for: .milliseconds(350))
            withAnimation(.easeOut(duration: 0.4)) { showsSun = true }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.4)) { isSlow = true }
        }
    }

    private func timezone(of place: Place) -> TimeZone {
        place.timezone.flatMap(TimeZone.init(identifier:)) ?? .current
    }
}
