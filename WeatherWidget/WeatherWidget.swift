//
//  WeatherWidget.swift
//  WeatherWidget
//
//  Home-screen widget, styled to match the app's editorial identity: Instrument
//  Serif numerals with a small raised degree, a hairline rule, and a pastel
//  frosted-card background. Built around fixed, fit-tested layouts so nothing
//  spills past the edges.
//

import WidgetKit
import SwiftUI

// MARK: - Timeline

struct WeatherEntry: TimelineEntry {
    let date: Date
    let snapshot: WeatherWidgetSnapshot
}

/// Every placed widget follows the app's own "now" rule: it reads the
/// app's published snapshot (or its own fetch, once that has gone stale)
/// and lays out a timeline that steps along the forecast hours exactly as
/// the app's hero does, so at any moment the two say the same thing. The
/// timeline is rebuilt when the record falls due for a fetch of its own
/// (about every forty-five minutes while the app stays closed), which keeps
/// a widget to thirty-odd reloads a day, comfortably inside the budget.
struct WeatherProvider: AppIntentTimelineProvider {
    /// How far ahead a timeline runs. WidgetKit often reloads later than
    /// asked; until it does, the face keeps following the clock rather than
    /// freezing on the fetch.
    private static let horizon: TimeInterval = 12 * 3600

    func placeholder(in context: Context) -> WeatherEntry {
        WeatherEntry(date: .now, snapshot: .placeholder)
    }

    /// A placed widget's quick look shows what is on file, and never the
    /// gallery's sample city as if it were real.
    func snapshot(for configuration: WidgetPlaceIntent, in context: Context) async -> WeatherEntry {
        let now = Date()
        let stored = configuration.place.map { storedSnapshot(for: $0, now: now) } ?? storedDeviceSnapshot(now: now)
        if let stored { return WeatherEntry(date: now, snapshot: stored.resolved(at: now)) }
        return WeatherEntry(date: now, snapshot: context.isPreview ? .placeholder : .empty)
    }

    /// The app's unit preferences, written on every load — never gated on the
    /// device-location publish, so a saved-cities-only Celsius user doesn't get
    /// Fahrenheit pinned widgets. The location record is the legacy fallback.
    static func unitPrefs() -> WidgetUnitPrefs {
        if let prefs = WeatherSnapshotStore.readUnitPrefs() { return prefs }
        if let loc = WeatherSnapshotStore.readLocation() {
            return WidgetUnitPrefs(temperatureUnit: loc.temperatureUnit,
                                   windSpeedUnit: loc.windSpeedUnit,
                                   precipitationUnit: loc.precipitationUnit)
        }
        return WidgetUnitPrefs(temperatureUnit: "fahrenheit",
                               windSpeedUnit: "mph", precipitationUnit: "inch")
    }

    func timeline(for configuration: WidgetPlaceIntent, in context: Context) async -> Timeline<WeatherEntry> {
        let now = Date()
        let resolved: WeatherWidgetSnapshot?
        if let pinned = configuration.place {
            resolved = await pinnedSnapshot(for: pinned, now: now)
        } else {
            resolved = await deviceSnapshot(now: now)
        }
        guard let snapshot = resolved else {
            // Nothing usable and no fetch to be had: say so, and try again
            // in half an hour.
            return Timeline(entries: [WeatherEntry(date: now, snapshot: .empty)],
                            policy: .after(now.addingTimeInterval(30 * 60)))
        }
        let expiry = snapshot.updatedAt.addingTimeInterval(WeatherWidgetSnapshot.maxAge)
        let end = min(now.addingTimeInterval(Self.horizon), expiry)
        var entries = snapshot.timeline(from: now, through: end)
            .map { WeatherEntry(date: $0.date, snapshot: $0.snapshot) }
        // A record that ages out before the next reload stops passing for
        // today's weather on the dot.
        if expiry < now.addingTimeInterval(Self.horizon) {
            entries.append(WeatherEntry(date: expiry, snapshot: .empty))
        }
        return Timeline(entries: entries, policy: .after(snapshot.nextReload(after: now)))
    }

    // MARK: Follow the device

    /// What the app (or this widget's own fetch) last filed, if it is recent
    /// and in the app's units. An old record from before the unit stamp is
    /// judged by the units its place record was written in.
    private func storedDeviceSnapshot(now: Date) -> WeatherWidgetSnapshot? {
        let unit = Self.unitPrefs().temperatureUnit
        guard let stored = WeatherSnapshotStore.read() else { return nil }
        let recordedUnit = stored.temperatureUnit ?? WeatherSnapshotStore.readLocation()?.temperatureUnit
        guard stored.isUsable(at: now, unit: unit), (recordedUnit ?? unit) == unit else { return nil }
        return stored
    }

    /// Follow-the-device widgets read what the app publishes, and fetch for
    /// themselves only once the app's reading has aged past the point where
    /// the app itself would stop showing it. Before that a fetch of our own
    /// could only disagree with the page (it has no station report), and it
    /// would multiply requests across every placed widget, the exact pattern
    /// that once got the app rate-limited.
    private func deviceSnapshot(now: Date) async -> WeatherWidgetSnapshot? {
        let stored = storedDeviceSnapshot(now: now)
        if let stored, !stored.needsRefetch(at: now) { return stored }
        guard let location = WeatherSnapshotStore.readLocation() else { return stored }
        if let fresh = await WidgetWeatherFetcher.fetch(location.applying(Self.unitPrefs())) {
            // The app may have published while the request was out; its
            // reading is the better one.
            if let latest = storedDeviceSnapshot(now: Date()), latest.updatedAt >= now { return latest }
            WeatherSnapshotStore.cache(fresh)
            return fresh
        }
        return stored
    }

    // MARK: Pinned to a city

    private func storedSnapshot(for pinned: WidgetPlaceEntity, now: Date) -> WeatherWidgetSnapshot? {
        let unit = Self.unitPrefs().temperatureUnit
        return WeatherSnapshotStore.read(forPlaceID: pinned.id, unit: unit)
            .flatMap { $0.isUsable(at: now, unit: unit) ? $0 : nil }
    }

    /// Pinned widgets show the app's own page for their city whenever the
    /// app has filed one (it does for every saved city it loads), and fetch
    /// for themselves (a single-location call) once that is due, by the same
    /// rule as the device widget. Unit preferences follow the app's, and are
    /// baked into the cache key so a unit change refetches promptly.
    private func pinnedSnapshot(for pinned: WidgetPlaceEntity, now: Date) async -> WeatherWidgetSnapshot? {
        let prefs = Self.unitPrefs()
        let stored = storedSnapshot(for: pinned, now: now)
        if let stored, !stored.needsRefetch(at: now) { return stored }
        let location = WidgetLocation(latitude: pinned.latitude,
                                      longitude: pinned.longitude,
                                      name: pinned.name,
                                      timezone: "auto",
                                      temperatureUnit: prefs.temperatureUnit,
                                      windSpeedUnit: prefs.windSpeedUnit,
                                      precipitationUnit: prefs.precipitationUnit,
                                      countryCode: pinned.countryCode)
        if let fresh = await WidgetWeatherFetcher.fetch(location) {
            if let latest = storedSnapshot(for: pinned, now: Date()), latest.updatedAt >= now { return latest }
            WeatherSnapshotStore.cache(fresh, forPlaceID: pinned.id, unit: prefs.temperatureUnit)
            return fresh
        }
        return stored
    }
}

// MARK: - Widget

struct WeatherWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WeatherSnapshotStore.widgetKind,
                               intent: WidgetPlaceIntent.self,
                               provider: WeatherProvider()) { entry in
            WeatherWidgetEntryView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("Haze")
        .description("Your local forecast at a glance. Edit the widget to pin a saved city.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge,
                            .accessoryInline, .accessoryCircular, .accessoryRectangular])
        .contentMarginsDisabled()
    }
}

struct WeatherWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WeatherWidgetSnapshot

    var body: some View {
        switch family {
        case .accessoryInline:
            InlineAccessoryView(snapshot: snapshot)
                .containerBackground(for: .widget) { Color.clear }
        case .accessoryCircular:
            CircularAccessoryView(snapshot: snapshot)
                .containerBackground(for: .widget) { AccessoryWidgetBackground() }
        case .accessoryRectangular:
            RectangularAccessoryView(snapshot: snapshot)
                .containerBackground(for: .widget) { Color.clear }
        case .systemSmall:
            SmallWidgetView(snapshot: snapshot)
                .containerBackground(for: .widget) { WidgetCardBackground(hexes: snapshot.skyHexes, symbol: snapshot.conditionSymbol) }
        case .systemLarge:
            LargeWidgetView(snapshot: snapshot)
                .containerBackground(for: .widget) { WidgetCardBackground(hexes: snapshot.skyHexes, symbol: snapshot.conditionSymbol) }
        default:
            MediumWidgetView(snapshot: snapshot)
                .containerBackground(for: .widget) { WidgetCardBackground(hexes: snapshot.skyHexes, symbol: snapshot.conditionSymbol) }
        }
    }
}

// MARK: - Spoken summaries

private extension WeatherWidgetSnapshot {
    /// One sentence for VoiceOver, in place of a dozen fragments (a glyph, a
    /// "72" and a separate "°", an arrow, "H:88°").
    var spokenSummary: String {
        guard !hours.isEmpty || !highLowText.isEmpty else {
            return "Haze. No forecast yet. Open Haze to load one."
        }
        var parts = [locationName, temperatureText]
        if conditionText != "—" { parts.append(conditionText) }
        if !highLowText.isEmpty { parts.append("high \(highText), low \(lowText)") }
        return parts.joined(separator: ", ")
    }
}

private extension WeatherWidgetHour {
    var spokenSummary: String {
        [time, conditionText, temp].compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: - Lock Screen accessories

/// "72° Partly Cloudy" on one Lock Screen line.
private struct InlineAccessoryView: View {
    let snapshot: WeatherWidgetSnapshot

    var body: some View {
        // Inline widgets render a single Label; keep it terse.
        Label("\(snapshot.temperatureText) \(snapshot.conditionText)",
              systemImage: snapshot.conditionSymbol)
            .accessibilityLabel(snapshot.spokenSummary)
    }
}

/// Condition glyph over the temperature, in the system's vibrant circle.
private struct CircularAccessoryView: View {
    let snapshot: WeatherWidgetSnapshot

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: snapshot.conditionSymbol)
                .font(.system(size: 14, weight: .medium))
            Text(snapshot.temperatureText)
                .font(.system(size: 18, weight: .semibold, design: .serif))
        }
        .widgetAccentable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snapshot.spokenSummary)
    }
}

/// Place, condition, and range — the small widget's story in vibrant text.
private struct RectangularAccessoryView: View {
    let snapshot: WeatherWidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: "location.fill")
                    .font(.system(size: 9, weight: .semibold))
                Text(snapshot.locationName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            .widgetAccentable()

            HStack(spacing: 5) {
                Image(systemName: snapshot.conditionSymbol)
                    .font(.system(size: 12))
                Text(snapshot.temperatureText)
                    .font(.system(size: 16, weight: .semibold, design: .serif))
                Text(snapshot.highLowText.isEmpty ? snapshot.conditionText : snapshot.highLowText)
                    .font(.system(size: 12))
                    .opacity(0.8)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snapshot.spokenSummary)
    }
}

// MARK: - Building blocks

/// Location name with a leading arrow, in the app's tracked sans for legibility.
private struct LocationLabel: View {
    let name: String
    var size: CGFloat = 14

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "location.fill")
                .font(.system(size: size - 3, weight: .semibold))
                .accessibilityHidden(true)
            Text(name)
                .font(.system(size: size, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(.white.opacity(0.9))
    }
}

/// Multicolor condition glyph. Decorative: the condition is always spoken
/// by the element it sits in.
private struct ConditionGlyph: View {
    let symbol: String
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.multicolor)
            .font(.system(size: size))
            .accessibilityHidden(true)
    }
}

/// Big serif temperature with a smaller, raised degree — the app's signature.
/// Read as one temperature, never as "72" and then a lone degree sign.
private struct TemperatureText: View {
    let text: String   // e.g. "81°"
    var size: CGFloat

    private var number: String { text.replacingOccurrences(of: "°", with: "") }
    private var hasDegree: Bool { text.contains("°") }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(number)
                .font(.displaySerif(size))
            if hasDegree {
                Text("°")
                    .font(.displaySerif(size * 0.58))
                    .baselineOffset(size * 0.16)
            }
        }
        .foregroundStyle(.white)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// One column of the hourly strip: time, glyph, temperature, spoken as one.
private struct HourCell: View {
    let hour: WeatherWidgetHour

    var body: some View {
        VStack(spacing: 5) {
            Text(hour.time)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Image(systemName: hour.symbol)
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 18))
                .frame(height: 20)
            Text(hour.temp)
                .font(.serif(16))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hour.spokenSummary)
    }
}

/// The hourly strip, keyed by position: the hour a clock falls back repeats
/// its label, and two identical cells must not collide. With no hours yet it
/// says what to do instead.
private struct HourStrip: View {
    let snapshot: WeatherWidgetSnapshot

    var body: some View {
        if snapshot.hours.isEmpty {
            Text("Open Haze to load a forecast")
                .font(.serif(14, italic: true))
                .foregroundStyle(.white.opacity(0.8))
                .frame(maxWidth: .infinity)
        } else {
            HStack(spacing: 0) {
                ForEach(Array(snapshot.hours.prefix(6).enumerated()), id: \.offset) { _, hour in
                    HourCell(hour: hour)
                }
            }
        }
    }
}

// MARK: - Small

private struct SmallWidgetView: View {
    let snapshot: WeatherWidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                LocationLabel(name: snapshot.locationName, size: 12)
                Spacer(minLength: 4)
                ConditionGlyph(symbol: snapshot.conditionSymbol, size: 20)
            }

            Spacer(minLength: 6)

            TemperatureText(text: snapshot.temperatureText, size: 54)

            Spacer(minLength: 6)

            Text(snapshot.conditionText)
                .font(.serif(15))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(snapshot.highLowText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snapshot.spokenSummary)
    }
}

// MARK: - Medium

private struct MediumWidgetView: View {
    let snapshot: WeatherWidgetSnapshot

    /// A high/low item: a small arrow + the serif temperature, mirroring the app.
    private func highLow(_ symbol: String, _ value: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.68))
            Text(value)
                .font(.serif(15))
                .foregroundStyle(.white.opacity(0.92))
        }
        .fixedSize()
    }

    var body: some View {
        VStack(spacing: 0) {
            // One headline row: big temperature (far left), the big glyph (far
            // right), and a centered cluster of high/low + location between them.
            // Spoken as a single sentence that also carries the condition,
            // which the row only shows as a glyph.
            HStack(alignment: .center, spacing: 8) {
                TemperatureText(text: snapshot.temperatureText, size: 56)
                    .padding(.leading, 8)
                    .offset(y: 4)

                Spacer(minLength: 8)

                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        highLow("arrow.up", snapshot.highText)
                        highLow("arrow.down", snapshot.lowText)
                    }
                    Text(snapshot.locationName)
                        .font(.serif(14, italic: true))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }

                Spacer(minLength: 8)

                ConditionGlyph(symbol: snapshot.conditionSymbol, size: 38)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(snapshot.spokenSummary)

            Spacer(minLength: 14)

            // The hourly strip, lifted up a little off the bottom.
            HourStrip(snapshot: snapshot)

            Spacer(minLength: 6)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Large

private struct LargeWidgetView: View {
    let snapshot: WeatherWidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header: temperature + condition on the left, glyph + location right.
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    TemperatureText(text: snapshot.temperatureText, size: 58)
                    Text(snapshot.conditionText)
                        .font(.serif(16, italic: true))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 6) {
                    ConditionGlyph(symbol: snapshot.conditionSymbol, size: 34)
                    LocationLabel(name: snapshot.locationName, size: 12)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(snapshot.spokenSummary)

            Spacer(minLength: 12)

            // Hourly strip.
            HourStrip(snapshot: snapshot)

            Spacer(minLength: 12)

            // Daily outlook, hairline-separated like the app's 10-day list.
            VStack(spacing: 0) {
                ForEach(Array((snapshot.days ?? []).prefix(5).enumerated()),
                        id: \.offset) { index, day in
                    if index > 0 {
                        Divider().overlay(.white.opacity(0.14))
                    }
                    HStack(spacing: 8) {
                        Text(day.name)
                            .font(.serif(15))
                            .foregroundStyle(.white)
                            .frame(width: 62, alignment: .leading)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: day.symbol)
                            .symbolRenderingMode(.multicolor)
                            .font(.system(size: 15))
                            .frame(width: 24)
                        Spacer(minLength: 0)
                        Text(day.low)
                            .font(.serif(15))
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(width: 40, alignment: .trailing)
                        Text(day.high)
                            .font(.serif(15))
                            .foregroundStyle(.white)
                            .frame(width: 40, alignment: .trailing)
                    }
                    .frame(maxHeight: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel([day.name, day.conditionText, "high \(day.high)", "low \(day.low)"]
                        .compactMap { $0 }.joined(separator: ", "))
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Preview

#Preview(as: .systemMedium) {
    WeatherWidget()
} timeline: {
    WeatherEntry(date: .now, snapshot: .placeholder)
}

#Preview(as: .systemLarge) {
    WeatherWidget()
} timeline: {
    WeatherEntry(date: .now, snapshot: .placeholder)
}
