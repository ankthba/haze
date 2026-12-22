//
//  MacStates.swift
//  HazeMac
//
//  What the page shows before there's a forecast: its own hero, waiting, while
//  the fetch is out, and a quiet apology with a way forward when it fails.
//

import SwiftUI

/// The window's own sky is already behind this; only the hero waits on it.
struct MacLoadingView: View {
    let place: Place?

    var body: some View {
        LoadingHero(place: place)
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .colorScheme(.dark)
    }
}

struct MacErrorView: View {
    let message: String
    let onRetry: () -> Void
    let onSearch: () -> Void

    var body: some View {
        ZStack {
            // The sky deepens under bad news.
            Color.black.opacity(0.35).ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.icloud")
                    .font(.system(size: 46))
                    .foregroundStyle(.white.opacity(0.85))
                Text("Couldn't load weather")
                    .font(.serif(.title2))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.serif(.subheadline))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)

                HStack(spacing: 12) {
                    Button(action: onRetry) {
                        Text("Try again")
                            .font(.serif(.body, weight: .medium))
                            // The prominent pill takes the white tint, and
                            // the label would otherwise be white on white.
                            .foregroundStyle(Color(hex: 0x0B1020))
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    Button(action: onSearch) {
                        Text("Search a city")
                            .font(.serif(.body, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                }
                .tint(.white)
                .padding(.top, 6)
            }
        }
        .colorScheme(.dark)
    }
}
