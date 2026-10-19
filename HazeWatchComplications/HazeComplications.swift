//
//  HazeComplications.swift
//  HazeWatchComplications
//
//  Watch face complications: temperature and condition at a glance, in the
//  corner, circle, inline and rectangular families. They render from the
//  shared snapshot, refreshing on WidgetKit's own schedule, and between
//  reloads step along the forecast hours by the phone app's own "now" rule.
//

import WidgetKit
import SwiftUI

struct ComplicationEntry: TimelineEntry {
    let date: Date
    let snapshot: WatchSnapshot
}

struct ComplicationProvider: TimelineProvider {
    /// How far ahead a timeline runs; the face keeps following the clock by
    /// the phone app's own rule until the next reload, however late it is.
    private static let horizon: TimeInterval = 12 * 3600

    func placeholder(in context: Context) -> ComplicationEntry {
        ComplicationEntry(date: .now, snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (ComplicationEntry) -> Void) {
        let now = Date()
        completion(ComplicationEntry(date: now,
                                     snapshot: WatchSnapshotStore.readShared()?.resolved(at: now) ?? .placeholder))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ComplicationEntry>) -> Void) {
        Task {
            // Prefer what the phone published; fetch only once the phone's
            // own page would have stopped showing it, keeping watch-side API
            // usage to one small request. An older reading still beats a
            // blank face if the fetch fails.
            let now = Date()
            var snapshot = WatchSnapshotStore.readShared()
            if snapshot.map({ !WatchSnapshotStore.isFresh($0, at: now) }) ?? true,
               let fresh = await WatchSnapshotStore.fetchOwn() {
                snapshot = fresh
            }
            guard let snapshot else {
                completion(Timeline(entries: [ComplicationEntry(date: now, snapshot: .placeholder)],
                                    policy: .after(now.addingTimeInterval(30 * 60))))
                return
            }
            // Entries step along the forecast hours exactly as the phone's
            // hero does, up to the point the record is too old to show.
            let expiry = snapshot.updatedAt.addingTimeInterval(12 * 3600)
            var entries = snapshot.timeline(from: now, through: min(now.addingTimeInterval(Self.horizon), expiry))
                .map { ComplicationEntry(date: $0.date, snapshot: $0.snapshot) }
            if expiry < now.addingTimeInterval(Self.horizon) {
                entries.append(ComplicationEntry(date: expiry, snapshot: .placeholder))
            }
            completion(Timeline(entries: entries,
                                policy: .after(WatchSnapshotStore.nextReload(for: snapshot, after: now))))
        }
    }
}

@main
struct HazeComplications: WidgetBundle {
    var body: some Widget {
        HazeComplication()
    }
}

struct HazeComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HazeComplication", provider: ComplicationProvider()) { entry in
            ComplicationView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Haze")
        .description("Current conditions at a glance.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner,
                            .accessoryInline, .accessoryRectangular])
    }
}

struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WatchSnapshot

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("\(snapshot.temperatureText) \(snapshot.conditionText)",
                  systemImage: snapshot.conditionSymbol)
                .accessibilityLabel(spokenSummary)

        case .accessoryCorner:
            Text(snapshot.temperatureText)
                .font(.system(size: 17, weight: .semibold, design: .serif))
                .widgetCurvesContent()
                .widgetLabel(snapshot.conditionText)

        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(snapshot.locationName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .widgetAccentable()
                HStack(spacing: 5) {
                    Image(systemName: snapshot.conditionSymbol)
                        .font(.system(size: 12))
                    Text(snapshot.temperatureText)
                        .font(.system(size: 16, weight: .semibold, design: .serif))
                    Text(snapshot.highLowText)
                        .font(.system(size: 11))
                        .opacity(0.8)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenSummary)

        default:   // .accessoryCircular
            VStack(spacing: 0) {
                Image(systemName: snapshot.conditionSymbol)
                    .font(.system(size: 13, weight: .medium))
                Text(snapshot.temperatureText)
                    .font(.system(size: 17, weight: .semibold, design: .serif))
            }
            .widgetAccentable()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenSummary)
        }
    }

    /// One sentence for VoiceOver in place of a glyph and two fragments.
    private var spokenSummary: String {
        var parts = [snapshot.locationName, snapshot.temperatureText]
        if snapshot.conditionText != "—" { parts.append(snapshot.conditionText) }
        if !snapshot.highLowText.isEmpty { parts.append("high \(snapshot.highText), low \(snapshot.lowText)") }
        return parts.joined(separator: ", ")
    }
}
