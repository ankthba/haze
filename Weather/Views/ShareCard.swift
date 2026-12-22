//
//  ShareCard.swift
//  Weather
//
//  A shareable page: the place under the sky it has right now, clouds, rain
//  and all, with the forecast written out and the hours ahead along the foot.
//  Set 4:5, the tallest a feed shows whole. The PNG renders lazily via
//  Transferable, only when a share actually happens.
//

import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// The share payload. Rendering happens inside the export closure, so opening
/// the share sheet costs nothing until a destination is picked.
struct ForecastShareCard: Transferable {
    let bundle: WeatherBundle
    /// The day in a sentence, as the page itself tells it.
    let brief: String
    let scene: SkyScene?

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { card in
            try await MainActor.run { try card.renderPNG() }
        }
        .suggestedFileName { "Haze – \($0.bundle.place.name).png" }
    }

    @MainActor
    func renderPNG() throws -> Data {
        let renderer = ImageRenderer(content: ShareCardView(bundle: bundle, brief: brief, scene: scene))
        renderer.scale = 3
        renderer.proposedSize = .init(width: 360, height: 450)
        #if canImport(UIKit)
        guard let data = renderer.uiImage?.pngData() else {
            throw CocoaError(.fileWriteUnknown)
        }
        #else
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else {
            throw CocoaError(.fileWriteUnknown)
        }
        #endif
        return data
    }
}

/// The card itself. Every size here is fixed: it is a picture, and shouldn't
/// come out differently for someone who reads in larger type.
struct ShareCardView: View {
    let bundle: WeatherBundle
    let brief: String
    let scene: SkyScene?

    private var condition: WeatherCondition { bundle.current.condition }

    /// Now, and every third hour after it.
    private var hours: [HourPoint] {
        let ahead = bundle.hourly.filter { $0.date > Date() }
        return stride(from: 2, to: ahead.count, by: 3).prefix(5).map { ahead[$0] }
    }

    var body: some View {
        ZStack {
            SkyBackground(condition: condition, now: Date(),
                          sunrise: bundle.today?.sunrise, sunset: bundle.today?.sunset,
                          scene: scene)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(bundle.place.name)
                        .font(.serif(size: 25, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Spacer(minLength: 12)
                    Text(Fmt.longDate(Date(), timezone: bundle.timezone))
                        .font(.serif(size: 13))
                        .foregroundStyle(.white.opacity(0.85))
                        .fixedSize()
                }

                Spacer(minLength: 0)

                HStack(alignment: .lastTextBaseline, spacing: 0) {
                    Text(Fmt.temp(bundle.current.temperature) + "°")
                        .font(.displaySerif(size: 150))
                        .padding(.leading, -5)
                        .fixedSize()
                    Spacer(minLength: 8)
                    if let today = bundle.today {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("High \(Fmt.tempDegree(today.tempMax))")
                            Text("Low \(Fmt.tempDegree(today.tempMin))")
                        }
                        .font(.serif(size: 15))
                        .foregroundStyle(.white.opacity(0.9))
                    }
                }
                .padding(.bottom, -10)

                Text(brief.isEmpty ? condition.description : brief)
                    .font(.serif(size: 18, italic: true))
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 16)

                PageRule()

                HStack(spacing: 0) {
                    ForEach(hours) { hour in
                        VStack(spacing: 5) {
                            Text(Fmt.hour(hour.date, timezone: bundle.timezone))
                                .font(.serif(size: 12))
                                .foregroundStyle(.white.opacity(0.85))
                            Image(systemName: WeatherCondition(code: hour.code, isDay: hour.isDay).symbolName)
                                .symbolRenderingMode(.multicolor)
                                .font(.system(size: 16))
                                .frame(height: 20)
                            Text(Fmt.tempDegree(hour.temperature))
                                .font(.serif(size: 16, weight: .medium))
                        }
                        .fixedSize()
                        if hour.id != hours.last?.id { Spacer(minLength: 0) }
                    }
                    Spacer(minLength: 26)
                    Text("haze")
                        .font(.displaySerif(size: 30))
                        .fixedSize()
                }
                .padding(.top, 13)
            }
            .foregroundStyle(.white)
            .padding(24)
        }
        .frame(width: 360, height: 450)
        .clipped()
        .dynamicTypeSize(.large)
        .colorScheme(.dark)
    }
}
