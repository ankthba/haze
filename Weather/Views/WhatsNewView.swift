//
//  WhatsNewView.swift
//  Weather
//
//  What an update brought, shown once on the first open after it and again
//  whenever Settings is asked. One page of notes on a sky the reader can
//  change: the new weather is easier shown than described.
//

import SwiftUI

enum WhatsNew {
    /// The version these notes describe. It changes only when the notes do,
    /// so a small fix release doesn't bring them back.
    static let version = "3.1"
    private static let seenKey = "whats_new_seen"

    static var isUnseen: Bool { UserDefaults.standard.string(forKey: seenKey) != version }
    static func markSeen() { UserDefaults.standard.set(version, forKey: seenKey) }
}

struct WhatsNewView: View {
    var onClose: () -> Void

    @Environment(\.controlRailEdge) private var railEdge
    @State private var weather = SampleWeather.sunset

    var body: some View {
        SampleSky(weather: weather) {
            VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(WhatsNew.version)
                        .font(.displaySerif(size: 168))
                        .foregroundStyle(.white)
                        .padding(.leading, -6)
                        .padding(.bottom, -14)
                        .accessibilityLabel("Haze \(WhatsNew.version)")
                        .accessibilityAddTraits(.isHeader)

                    Text("Haze now draws its own weather. The clouds move, rain runs off the glass, and snow piles up on it. Pick rain or snow and watch the bar below.")
                        .font(.serif(.title3))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)

                    // Glass, so what falls lands on it.
                    skyChoice
                        .padding(.top, 26)
                        .padding(.bottom, 34)

                    note("Sunrise and sunset", "A new page for each, with the score, the best minutes to look and the sky you can expect. It also spots storms that clear in time for a dramatic one.")
                    note("Night", "On a clear night, keep an eye out for a shooting star.")
                    note("Daily brief", "Rewritten to be more useful, like when the rain starts and when it stops.")
                    note("Radar", "Rain moves smoothly from the hours just gone into the next twelve, and it no longer flickers.")
                    note("Search", "Misspell it, or use a postcode, an airport or a park.")
                    note("Locations", "The weather now sits beside every place you’ve saved.")
                    #if os(iOS)
                    note("Sharing", "Send today’s forecast as a picture, under that city’s own sky.")
                    #endif
                    note("Weather advisories", "Laid out in clear sections, so the important part is easy to find.")
                    #if os(iOS)
                    note("Widgets", "They wear the same clouds as the app.")
                    #endif
                    #if os(iOS)
                    note("Icons", "Five to choose from. Tap one to wear it.") {
                        AppIconPicker(showsCaption: false).padding(.top, 10)
                    }
                    #endif
                }
                .frame(maxWidth: 460, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 26)
                .padding(.top, 34)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            // The notes dissolve before the button rather than running under it.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 44)
                }
                .ignoresSafeArea(edges: .top)
            }
                PageButton(title: "Continue") {
                    Haptics.tap()
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: 460)
                .padding(.horizontal, 26)
                .padding(.bottom, 14)
            }
        }
        .macSheetFrame()
        .railItems(railEdge == nil ? [] : [.close("Close What's New") { onClose() }])
        .onAppear { WhatsNew.markSeen() }
    }

    private var skyChoice: some View {
        let words = WordChoice(label: "Sky", selection: $weather,
                               options: SampleWeather.allCases.map { ($0, $0.name) })
        return ViewThatFits(in: .horizontal) {
            words.frame(maxWidth: .infinity)
            ScrollView(.horizontal) { words }.scrollIndicators(.hidden)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 3)
        .hazeGlass(Capsule(), frost: 0.16, blurRadius: 14)
    }

    private func note(_ title: String, _ text: String) -> some View {
        note(title, text) { EmptyView() }
    }

    private func note(_ title: String, _ text: String,
                      @ViewBuilder more: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            PageRule().padding(.bottom, 13)
            Text(title)
                .font(.serif(.body, weight: .semibold))
                .foregroundStyle(.white)
            Text(text)
                .font(.serif(.body))
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            more()
        }
        .padding(.bottom, 16)
    }
}
