//
//  AppIconPicker.swift
//  Weather
//
//  Alternate home-screen icons: the wordmark under each of the app's own sky
//  palettes. A row of the five icons, current one ringed.
//

#if os(iOS)

import SwiftUI
import UIKit

enum AppIconOption: String, CaseIterable, Identifiable {
    case day, dusk, dawn, night, snow

    var id: String { rawValue }

    /// nil = the primary icon (the day sky); anything else is an alternate asset name.
    var assetName: String? {
        switch self {
        case .day:   nil
        case .dusk:  "AppIconDusk"
        case .dawn:  "AppIconDawn"
        case .night: "AppIconNight"
        case .snow:  "AppIconSnow"
        }
    }

    var label: String {
        switch self {
        case .dusk: "Sunset"
        case .day: "Day"
        case .dawn: "Dawn"
        case .night: "Night"
        case .snow: "Snow"
        }
    }

    /// The icon itself as the home screen draws it, rendered from the .icon
    /// files by Icon Composer's `ictool`; an app can't read those back.
    var art: String { "IconArt" + rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    static var current: AppIconOption {
        let name = UIApplication.shared.alternateIconName
        return allCases.first { $0.assetName == name } ?? .day
    }
}

struct AppIconPicker: View {
    var showsCaption = true
    @State private var selection = AppIconOption.current
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(AppIconOption.allCases) { option in
                    Button {
                        Haptics.tap()
                        apply(option)
                    } label: {
                        Image(option.art)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(1, contentMode: .fit)
                            .padding(4)
                            .overlay {
                                GeometryReader { geo in
                                    RoundedRectangle(cornerRadius: geo.size.width * 0.265, style: .continuous)
                                        .strokeBorder(.white, lineWidth: 2)
                                        .opacity(selection == option ? 1 : 0)
                                }
                            }
                            .frame(maxWidth: 76)
                            .accessibilityLabel("\(option.label) icon")
                            .accessibilityAddTraits(selection == option ? [.isSelected] : [])
                    }
                    .buttonStyle(.plain)
                }
            }

            if showsCaption || failed {
                Text(failed
                     ? "This icon couldn't be set."
                     : "Choose the sky the app wears on your home screen.")
                    .font(.serif(.caption))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .onAppear { selection = AppIconOption.current }
    }

    private func apply(_ option: AppIconOption) {
        guard option != selection else { return }
        // Nothing to do if the device doesn't support alternates.
        guard UIApplication.shared.supportsAlternateIcons else {
            failed = true
            return
        }
        UIApplication.shared.setAlternateIconName(option.assetName) { error in
            Task { @MainActor in
                if error == nil {
                    selection = option
                    failed = false
                } else {
                    failed = true
                }
            }
        }
    }
}

#endif
