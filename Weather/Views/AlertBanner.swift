//
//  AlertBanner.swift
//  Weather
//
//  Active NWS advisories, in the app's editorial voice: a pill that lives in
//  the top bar beside the controls — no flashing chrome, just an accent that
//  says how seriously to take it. Tapping opens the full advisory text.
//

import SwiftUI

/// The advisory as a pill sized to sit in the top bar, snug between the
/// locations button and the radar/settings pair. Same 38pt height and same
/// glass as those buttons, so the row reads as one piece of chrome.
struct AlertPill: View {
    let alerts: [WeatherAlert]
    var onOpen: () -> Void

    private var lead: WeatherAlert? {
        alerts.first(where: \.isUrgent) ?? alerts.first
    }

    private var accent: Color {
        (lead?.isUrgent ?? false) ? Color(hex: 0xFF7A6B) : Color(hex: 0xF5C46B)
    }

    var body: some View {
        if let lead {
            Button {
                Haptics.tap()
                onOpen()
            } label: {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                    Text(lead.event)
                        .font(.serif(.footnote, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    if alerts.count > 1 {
                        Text("+\(alerts.count - 1)")
                            .font(.serif(.caption2, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                // Fills the gap between the controls rather than shrink-wrapping
                // the event name, so the row reads as one deliberate bar.
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                // The buttons' own material, tinted by how serious this is —
                // one family of chrome across the whole row.
                .unlessLiquidGlass { $0.background(Capsule().fill(accent.opacity(0.16))) }
                .hazeGlass(Capsule(), interactive: true, tint: accent.opacity(0.28))
                .unlessLiquidGlass {
                    $0.overlay(Capsule().strokeBorder(accent.opacity(0.5), lineWidth: 0.8))
                        .clipShape(Capsule())
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(lead.event)\(alerts.count > 1 ? ", plus \(alerts.count - 1) more" : ""). Opens the full advisory.")
        }
    }
}

// MARK: - Full advisory sheet

struct AlertDetailView: View {
    let alerts: [WeatherAlert]
    /// Set when shown as a card in the Mac window rather than a sheet.
    var onClose: (() -> Void)? = nil
    /// The place's clock, for when each advisory runs out.
    var timezone: TimeZone = .current
    /// The place the advisories are for: its sky stands behind the sheet.
    var sky: WeatherBundle? = nil
    @Environment(\.dismiss) private var dismiss
    /// On the iPhone Duo the close button stands in the rail.
    @Environment(\.controlRailEdge) private var railEdge

    var body: some View {
        ZStack {
            // The same sky as the page it came from, as Settings has.
            if let sky {
                SkyBackground(condition: sky.current.condition,
                              now: Date(),
                              sunrise: sky.today?.sunrise,
                              sunset: sky.today?.sunset)
            } else {
                LinearGradient(colors: [Color(hex: 0x2A2030), Color(hex: 0x0B1020)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            CardLabel(systemImage: "exclamationmark.triangle",
                                      title: "Active Advisories")
                            // The card below names it; this only counts.
                            Text(alerts.count == 1
                                 ? "One advisory in force"
                                 : "\(alerts.count) advisories in force")
                                .font(.serif(size: 27))
                                .foregroundStyle(.white)
                                .minimumScaleFactor(0.7)
                        }
                        Spacer(minLength: 12)
                        if railEdge == nil {
                            Button {
                                Haptics.tap()
                                if let onClose { onClose() } else { dismiss() }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(width: 38, height: 38)
                            }
                            .buttonStyle(CardButtonStyle())
                            .keyboardShortcut(.cancelAction)
                            .accessibilityLabel("Close advisories")
                        }
                    }

                    ForEach(alerts) { alert in
                        advisory(alert)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
        }
        .colorScheme(.dark)
        .macSheetFrame()
        .railItems(railEdge == nil ? [] : [.close("Close advisories") { if let onClose { onClose() } else { dismiss() } }])
    }

    private func advisory(_ alert: WeatherAlert) -> some View {
        let accent = alert.isUrgent ? Color(hex: 0xFF9A8C) : Color(hex: 0xF5C46B)
        let sections = AlertText.sections(alert.details)
        return VStack(alignment: .leading, spacing: 0) {
            // What it is, how serious, and how long it runs.
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(alert.severity == "Unknown" ? "Advisory" : alert.severity)
                        .font(.serif(.caption, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(1.3)
                }
                .foregroundStyle(accent)

                Text(alert.event)
                    .font(.serif(size: 24, relativeTo: .title2))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)

                if let ends = alert.ends {
                    Text("Until \(Self.until(ends, timezone: timezone))")
                        .font(.serif(.subheadline, italic: true))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .padding(.bottom, sections.isEmpty ? 0 : 16)

            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                Rectangle().fill(.white.opacity(0.10)).frame(height: 0.5)
                VStack(alignment: .leading, spacing: 5) {
                    if let label = section.label {
                        Text(label)
                            .font(.serif(.caption, weight: .semibold))
                            .textCase(.uppercase)
                            .tracking(1.3)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Text(section.body)
                        .font(.serif(.callout))
                        .lineSpacing(3)
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 13)
            }

            if let instruction = alert.instruction.map(AlertText.reflowed), !instruction.isEmpty {
                // What to do about it, set apart from what it is.
                VStack(alignment: .leading, spacing: 5) {
                    Text("What to do")
                        .font(.serif(.caption, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(1.3)
                        .foregroundStyle(accent)
                    Text(instruction)
                        .font(.serif(.callout))
                        .lineSpacing(3)
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.top, 4)
            }

            Text(alert.source)
                .font(.serif(.caption))
                .foregroundStyle(.white.opacity(0.5))
                .padding(.top, 14)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hazeGlass(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// "Sunday at 12:00 AM", on the place's own clock.
    private static func until(_ date: Date, timezone: TimeZone) -> String {
        var day = Date.FormatStyle().weekday(.wide)
        day.timeZone = timezone
        return "\(date.formatted(day)) at \(Fmt.time(date, timezone: timezone))"
    }
}

/// The NWS writes its advisories for teletype: lines broken at a fixed
/// column, and the body as starred WHAT / WHERE / WHEN / IMPACTS paragraphs.
/// This turns that into running prose under plain labels.
nonisolated enum AlertText {
    struct Section: Equatable {
        /// "What", "Where", "Impacts"; nil for an unlabelled paragraph.
        let label: String?
        let body: String
    }

    /// One paragraph's hard-wrapped lines joined back into a sentence.
    static func reflowed(_ text: String) -> String {
        paragraphs(text).joined(separator: "\n\n")
    }

    static func sections(_ text: String) -> [Section] {
        paragraphs(text).compactMap { paragraph in
            var body = paragraph
            var label: String?
            if body.hasPrefix("*") {
                body = String(body.dropFirst()).trimmingCharacters(in: .whitespaces)
                if let dots = body.range(of: "..."),
                   body[..<dots.lowerBound].count <= 32,
                   body[..<dots.lowerBound].allSatisfy({ $0.isUppercase || $0 == " " || $0 == "/" || $0 == "&" }) {
                    label = body[..<dots.lowerBound].capitalized
                    body = String(body[dots.upperBound...]).trimmingCharacters(in: .whitespaces)
                }
            }
            // "...HEADLINE IN EFFECT..." loses its teletype dots.
            while body.hasPrefix(".") { body.removeFirst() }
            while body.hasSuffix("..") { body.removeLast() }
            body = body.trimmingCharacters(in: .whitespaces)
            return body.isEmpty ? nil : Section(label: label, body: body)
        }
    }

    private static func paragraphs(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { block in
                block.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
            }
            .filter { !$0.isEmpty }
    }
}
