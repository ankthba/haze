//
//  WidgetTheme.swift
//  WeatherWidget
//
//  Shared look for the widget: EB Garamond registration + helper, and the
//  pastel "frosted card" background that mirrors the app's GlassCard so the
//  widget reads as the same matte, dimensional surface.
//

import SwiftUI
import CoreText

// MARK: - Fonts

enum WidgetFonts {
    /// Register the bundled EB Garamond faces inside the widget process so
    /// `Font.custom` can find them (the Info.plist is auto-generated). Tries the
    /// bundle root and a `Fonts` subdirectory so it works however the resources
    /// land in the .appex.
    static func register() {
        for name in ["EBGaramondLF-Regular", "EBGaramondLF-Italic",
                     "InstrumentSerif-Regular"] {
            let url = Bundle.main.url(forResource: name, withExtension: "ttf")
                ?? Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts")
            guard let url else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension Font {
    /// EB Garamond (lining figures) at a fixed size (falls back to the system
    /// serif if the custom face somehow isn't registered).
    static func serif(_ size: CGFloat, italic: Bool = false) -> Font {
        .custom(italic ? "EBGaramondLF-Italic" : "EBGaramondLF-Regular", size: size)
    }

    /// Instrument Serif, used solely for the temperature numerals to match the
    /// app's hero temperature.
    static func displaySerif(_ size: CGFloat) -> Font {
        .custom("InstrumentSerif-Regular", size: size)
    }
}

// MARK: - Pastel frosted background

/// A soft, pastel, matte rendition of the sky — the widget equivalent of the
/// app's GlassCard: the conditions gradient lightened toward white, with a
/// top-lit sheen and a faint bottom shade for a gently dimensional, 3D feel.
struct WidgetCardBackground: View {
    let hexes: [UInt]
    /// The condition's symbol, which says how much cloud to hang in the sky.
    var symbol: String? = nil

    /// Blend a hex color toward white for a subtle, card-like softening — kept
    /// very light so the widget matches the app's actual sky colours.
    private func pastel(_ hex: UInt, _ amount: Double = 0.06) -> Color {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        return Color(.sRGB,
                     red: r + (1 - r) * amount,
                     green: g + (1 - g) * amount,
                     blue: b + (1 - b) * amount)
    }

    /// The conditions colors lightened to pastel and spread evenly as gradient
    /// stops, so the wash flows smoothly top-to-bottom.
    private var pastelStops: [Gradient.Stop] {
        let colors = hexes
        guard colors.count > 1 else {
            return [.init(color: pastel(colors.first ?? 0x6FA8DC), location: 0),
                    .init(color: pastel(colors.first ?? 0x6FA8DC), location: 1)]
        }
        var stops: [Gradient.Stop] = []
        let lastIndex = Double(colors.count - 1)
        for (i, hex) in colors.enumerated() {
            stops.append(.init(color: pastel(hex), location: Double(i) / lastIndex))
        }
        return stops
    }

    var body: some View {
        ZStack {
            // Pastel conditions gradient — the soft, washed base.
            LinearGradient(gradient: Gradient(stops: pastelStops),
                           startPoint: .top, endPoint: .bottom)

            // The app's own cloud for this sort of sky, as a still.
            if let symbol { WidgetClouds(symbol: symbol, hexes: hexes) }

            // Whisper of a diagonal frosted sheen → a gentle 3D lift like GlassCard.
            LinearGradient(colors: [.white.opacity(0.14), .white.opacity(0.0)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)

            // Very soft rim of light easing far down from the top (no hard band).
            LinearGradient(stops: [
                .init(color: .white.opacity(0.16), location: 0.0),
                .init(color: .white.opacity(0.04), location: 0.22),
                .init(color: .clear, location: 0.55)
            ], startPoint: .top, endPoint: .bottom)

            // Faint shade pooling low for the gentlest depth.
            LinearGradient(stops: [
                .init(color: .clear, location: 0.7),
                .init(color: .black.opacity(0.04), location: 1.0)
            ], startPoint: .top, endPoint: .bottom)

            // The app's deepened-sky scrim, so the widget carries the same
            // contrasted look as the home screen and white type reads well.
            Color.black.opacity(0.22)
        }
        .saturation(0.96)
    }
}

// MARK: - Clouds

/// The app's rendered cloud, baked: a widget can't run the sky's shader, so
/// it hangs one of four stills (a few clouds, scattered, broken, overcast)
/// made from the same maths, coloured by the hour's own sky so it is white
/// at noon, warm at dusk and nearly gone at night.
struct WidgetClouds: View {
    let symbol: String
    let hexes: [UInt]

    /// How much cloud the condition means: 0 is a clear sky.
    static func level(symbol: String) -> Int {
        if symbol == "moon.stars.fill" { return 0 }
        if symbol.hasPrefix("sun.max") || symbol.hasPrefix("moon") { return 1 }
        if symbol == "cloud.sun.fill" || symbol == "cloud.moon.fill" { return 2 }
        if symbol.hasPrefix("cloud.sun") || symbol.hasPrefix("cloud.moon") || symbol == "sun.haze.fill" { return 3 }
        return 4
    }

    private func channels(_ hex: UInt) -> (Double, Double, Double) {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    /// How bright the hour is, from the sky it was given.
    private var daylight: Double {
        let (r, g, b) = channels(hexes.first ?? 0x3D86E6)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return min(max((luminance - 0.10) / 0.30, 0), 1)
    }

    /// White by day; toward the horizon's own colour as the light goes, so
    /// evening cloud is warm and night cloud is a dark blue.
    private var tint: Color {
        let (r, g, b) = channels(hexes.last ?? 0xBCD7F1)
        let keep = 0.45 + 0.55 * daylight
        return Color(.sRGB, red: r + (1 - r) * keep, green: g + (1 - g) * keep, blue: b + (1 - b) * keep)
    }

    var body: some View {
        let level = Self.level(symbol: symbol)
        if level > 0, let image = UIImage(named: "cloud-\(level)") {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .colorMultiply(tint)
                .opacity((level == 4 ? 0.55 : 0.80) * (0.35 + 0.65 * daylight))
        }
    }
}
