//
//  SunEventsView.swift
//  Weather
//
//  Tap the sun readout in the bottom bar to open this page: the next sunrise
//  or sunset, rated for how likely it is to be worth stepping outside (or
//  setting an alarm) for. Behind it is that sky as it should look from the
//  street: the app's own, drawn with the cloud the forecast has for that hour
//  and the sun where it will be. The page is set like the main one: a figure,
//  a word for it, a sentence, and then the numbers it came from.
//

import SwiftUI

/// The tiers' display colors live with the view: the model stays pure data.
/// Internal, so the bottom bar can tint its one-word rating the same way.
extension SunQuality.Tier {
    var accent: Color {
        switch self {
        case .poor:        return Color(hex: 0xC3C9D2)
        case .fair:        return Color(hex: 0xDDE2E7)
        case .good:        return Color(hex: 0xF4D08A)
        case .great:       return Color(hex: 0xFAC48A)
        case .spectacular: return Color(hex: 0xFFB59C)
        }
    }
}

struct SunEventsView: View {
    let bundle: WeatherBundle
    let unit: TemperatureUnit
    /// The side the opening tap asked for; nil features the next event.
    var initialKind: SunEvent.Kind? = nil
    /// The register the verdicts are written in, from the whimsy setting.
    var voice: Voice = .editorial
    /// Set when the page is shown as a card in the Mac window rather than a
    /// presented sheet: closing goes here instead of through `dismiss`.
    var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    /// On the iPhone Duo the close button stands in the rail.
    @Environment(\.controlRailEdge) private var railEdge
    @State private var selectedID: String?

    private var timezone: TimeZone { bundle.timezone }

    private var events: [SunEvent] {
        let events = SunQuality.upcomingEvents(in: bundle)
        #if DEBUG
        // `-hazeStormSunset`: every sunset is a storm clearing, for a look at one.
        if let staged = UserDefaults.standard.string(forKey: "hazeSunsetCloud")?.split(separator: ",").compactMap({ Double($0) }),
           staged.count == 4 {
            // `-hazeSunsetCloud high,mid,low,score`
            return events.map { event in
                SunEvent(kind: event.kind, date: event.date, rating: .init(
                    score: Int(staged[3]), canvas: 80, horizon: 80, clarity: 90, rainRisk: 0,
                    cloudHigh: staged[0], cloudMid: staged[1], cloudLow: staged[2], humidity: 55,
                    visibility: 24_000))
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-hazeStormSunset") {
            return events.map { event in
                guard event.kind == .sunset else { return event }
                return SunEvent(kind: .sunset, date: event.date, rating: .init(
                    score: 93, canvas: 100, horizon: 97, clarity: 92, rainRisk: 10,
                    cloudHigh: 85, cloudMid: 45, cloudLow: 20, humidity: 84,
                    visibility: 24_000, clearing: 1))
            }
        }
        #endif
        return events
    }

    /// The event the headline describes: the tapped row, or the next one up.
    private var featured: SunEvent? {
        events.first { $0.id == selectedID } ?? events.first
    }

    /// The next sunset and the next sunrise, in the order they'll arrive:
    /// the pair the switcher at the top of the page offers.
    private var nextPair: [SunEvent] {
        var pair: [SunEvent] = []
        if let sunset = events.first(where: { $0.kind == .sunset }) { pair.append(sunset) }
        if let sunrise = events.first(where: { $0.kind == .sunrise }) { pair.append(sunrise) }
        return pair.sorted { $0.date < $1.date }
    }

    var body: some View {
        ZStack {
            if let featured {
                SunSky(bundle: bundle, event: featured)
            } else {
                Color(hex: 0x1E2742).ignoresSafeArea()
            }

            ScrollView {
                VStack(spacing: 38) {
                    if let event = featured {
                        VStack(spacing: 0) {
                            eventSwitcher
                            header(event)
                        }
                        moments(event)
                        if events.count > 1 { daysAhead }
                        if let rating = event.rating { conditions(event, rating) }
                    }
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 36)
            }
            .scrollIndicators(.hidden)
            .safeAreaInset(edge: .top) { Color.clear.frame(height: Platform.sheetTopInset) }

            TopScrollBlur(maxRadius: 8, height: 72)
                .allowsHitTesting(false)

            if railEdge == nil { topBar }
        }
        .colorScheme(.dark)
        .presentationDragIndicator(.visible)
        .presentationBackground(.clear)
        .railItems(railEdge == nil ? [] : [.close { if let onClose { onClose() } else { dismiss() } }])
        .macSheetFrame()
        .animation(.easeInOut(duration: 0.45), value: selectedID)
        .onAppear {
            // The tapped side of the bar, or the screenshot rig's override.
            if ProcessInfo.processInfo.arguments.contains("-showSunrise") {
                selectedID = events.first { $0.kind == .sunrise }?.id
            } else if let initialKind {
                selectedID = events.first { $0.kind == initialKind }?.id
            }
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        VStack {
            HStack {
                Spacer()
                Button {
                    if let onClose { onClose() } else { dismiss() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(CardButtonStyle())
                .keyboardShortcut(.cancelAction)
                .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            Spacer()
        }
    }

    // MARK: - Headline

    private func name(_ event: SunEvent) -> String {
        "\(dayLabel(event.date))\u{2019}s \(event.kind.rawValue.lowercased())"
    }

    /// Both upcoming events side by side, so the friend deciding tonight
    /// whether tomorrow's sunrise deserves an alarm can turn between them. A
    /// day picked from the list below joins them while it's on show.
    private var eventSwitcher: some View {
        var shown = nextPair
        if let featured, !shown.contains(where: { $0.id == featured.id }) { shown = [featured] }
        let words = WordChoice(
            label: "Event",
            selection: Binding(get: { featured?.id ?? "" }, set: { selectedID = $0 }),
            options: shown.map { ($0.id, name($0)) }, spacing: 22)
        return ViewThatFits(in: .horizontal) {
            words
            ScrollView(.horizontal) { words }.scrollIndicators(.hidden)
        }
        .padding(.horizontal, 24)
    }

    /// Set as the main page sets the weather: the figure, what to call it,
    /// and a sentence.
    private func header(_ event: SunEvent) -> some View {
        VStack(spacing: 0) {
            Text(event.rating.map { "\($0.score)" } ?? "–")
                .font(.displaySerif(size: 118))
                .foregroundStyle(.white)
                .contentTransition(.numericText())
                .padding(.top, 6)

            Text(event.rating?.tier.rawValue ?? "Too far off to rate")
                .font(.serif(.title3, italic: true))
                .foregroundStyle(.white)
                .padding(.top, -6)

            Text("\(event.kind.rawValue) at \(Fmt.time(event.date, timezone: timezone))")
                .font(.serif(.subheadline))
                .foregroundStyle(.white.opacity(0.88))
                .padding(.top, 8)

            if let rating = event.rating {
                Text(SunQuality.narrative(kind: event.kind, rating: rating,
                                          eventDate: event.date, timezone: timezone,
                                          voice: voice))
                    .font(.serif(.callout, italic: true))
                    .foregroundStyle(.white.opacity(0.88))
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320)
                    .padding(.top, 14)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - The particulars

    /// When to be there, and which way to face.
    private func moments(_ event: SunEvent) -> some View {
        let isSunset = event.kind == .sunset
        func time(_ minutes: Double) -> String {
            Fmt.time(event.date.addingTimeInterval(minutes * 60), timezone: timezone)
        }
        let azimuth = SunPosition.azimuth(date: event.date,
                                          latitude: bundle.place.latitude,
                                          longitude: bundle.place.longitude)
        let colorful = (event.rating?.score ?? 0) >= 45
        return HStack(alignment: .top, spacing: 0) {
            fact(isSunset ? "Golden from" : "Golden until", time(isSunset ? -60 : 60))
            if colorful {
                fact("Best color", time(isSunset ? 15 : -15))
            } else if let daylight = daylightSpan(event) {
                fact("Daylight", daylight)
            }
            fact("Face", compass(azimuth))
        }
        .padding(.horizontal, 14)
    }

    /// The forecast the verdict was made from.
    private func conditions(_ event: SunEvent, _ rating: SunQuality.Rating) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            CardLabel(systemImage: "cloud", title: "The Sky at \(event.kind.rawValue)")
                .padding(.horizontal, 24)
            Group {
                HStack(alignment: .top, spacing: 0) {
                    fact("High cloud", Fmt.percent(rating.cloudHigh))
                    fact("Mid cloud", Fmt.percent(rating.cloudMid))
                    fact("Low cloud", Fmt.percent(rating.cloudLow))
                }
                HStack(alignment: .top, spacing: 0) {
                    fact("Rain", Fmt.percent(Double(rating.rainRisk)))
                    fact("Humidity", Fmt.percent(rating.humidity))
                    if let visibility = rating.visibility {
                        fact("Visibility", Fmt.visibility(visibility, unit: unit))
                    }
                }
            }
            .padding(.horizontal, 14)
            Text("High cloud catches the color. Low cloud hides it.")
                .font(.serif(.footnote, italic: true))
                .foregroundStyle(.white.opacity(0.7))
                .frame(maxWidth: .infinity)
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Text(label)
                .font(.serif(.footnote))
                .foregroundStyle(.white.opacity(0.7))
            Text(value)
                .font(.serif(.title3))
                .foregroundStyle(.white)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func compass(_ degrees: Double) -> String {
        let names = ["North", "Northeast", "East", "Southeast", "South", "Southwest", "West", "Northwest"]
        return names[Int((degrees / 45).rounded()) % 8]
    }

    /// "13h 12m" for the event's own day, when the daily window covers it.
    private func daylightSpan(_ event: SunEvent) -> String? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timezone
        guard let day = bundle.daily.first(where: { cal.isDate($0.date, inSameDayAs: event.date) }),
              let sunrise = day.sunrise, let sunset = day.sunset, sunset > sunrise
        else { return nil }
        let minutes = Int(sunset.timeIntervalSince(sunrise) / 60)
        return "\(minutes / 60)h \(minutes % 60)m"
    }

    // MARK: - The days ahead

    /// The same strip the hours are on the main page. Tap one to turn to it.
    private var daysAhead: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardLabel(systemImage: "calendar", title: "The Days Ahead")
                .padding(.horizontal, 24)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) {
                    ForEach(events.prefix(12)) { event in
                        Button {
                            Haptics.selection()
                            selectedID = event.id
                        } label: {
                            eventColumn(event)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
            }
            .horizontalFadeEdges()
        }
    }

    private func eventColumn(_ event: SunEvent) -> some View {
        let isFeatured = event.id == featured?.id
        return VStack(spacing: 8) {
            Text(Fmt.weekday(event.date, timezone: timezone))
                .font(.serif(.subheadline, weight: .semibold))
                .foregroundStyle(.white.opacity(isFeatured ? 1 : 0.8))
            Image(systemName: event.kind.symbolName)
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 20))
                .frame(height: 26)
            Text(event.rating.map { "\($0.score)" } ?? "–")
                .font(.serif(.title2))
                .foregroundStyle(.white)
            Text(event.rating?.tier.rawValue ?? " ")
                .font(.serif(size: 13, weight: .medium))
                .foregroundStyle(event.rating?.tier.accent ?? .white)
            Capsule().fill(.white).frame(width: 16, height: 1.5)
                .opacity(isFeatured ? 1 : 0)
        }
        .frame(minWidth: 46)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary(event))
        .accessibilityAddTraits(isFeatured ? .isSelected : [])
    }

    private func accessibilitySummary(_ event: SunEvent) -> String {
        let when = "\(dayLabel(event.date)) \(event.kind.rawValue.lowercased()) at \(Fmt.time(event.date, timezone: timezone))"
        guard let rating = event.rating else { return "\(when), not yet rated" }
        return "\(when), rated \(rating.score) out of 100, \(rating.tier.rawValue)"
    }

    // MARK: - Helpers

    /// "Today", "Tomorrow", then weekday names.
    private func dayLabel(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timezone
        if cal.isDate(date, inSameDayAs: Date()) { return "Today" }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: Date()),
           cal.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow" }
        return Fmt.fullWeekday(date, timezone: timezone)
    }
}

// MARK: - The promised sky

/// The sky the forecast has for the event, a few minutes to the bright side of
/// the horizon: the main page's own cloud, the same one it will be showing when
/// the time comes, over air whose color is worked out from the sun's angle and
/// how hazy the hour will be (see `Atmosphere`).
private struct SunSky: View {
    let bundle: WeatherBundle
    let event: SunEvent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var picture: CGImage?

    private var isSunset: Bool { event.kind == .sunset }

    private var hour: HourPoint? {
        bundle.hourly.min {
            abs($0.date.timeIntervalSince(event.date)) < abs($1.date.timeIntervalSince(event.date))
        }
    }

    /// How thick the air is, from how far you'll be able to see and how damp
    /// it is. Air that has just been rained on is the cleanest there is.
    private var haze: Double {
        if let rating = event.rating, rating.clearing >= 0.5 { return 1.2 }
        let sight = (event.rating?.visibility ?? hour?.visibility ?? 20_000) / 1000
        let humidity = event.rating?.humidity ?? hour?.humidity ?? 60
        let fromSight = 1.6 * min(max(20 / max(sight, 1), 1), 6)
        let thick = fromSight + 1.8 * min(max((humidity - 60) / 35, 0), 1)
        return (thick * 10).rounded() / 10
    }

    /// The condition as the main page would name it. When it's dry, the cloud
    /// layers decide rather than the hour's code: a code calls any sheet of
    /// high cloud overcast, and that sheet is the very thing that lights up.
    private var code: Int {
        let code = hour?.code ?? bundle.today(at: event.date)?.code ?? 1
        guard let rating = event.rating, code <= 3 || rating.clearing >= 0.5 else { return code }
        let cover = max(rating.cloudHigh, rating.cloudMid, rating.cloudLow)
        if cover < 12 { return 0 }
        if cover < 30 { return 1 }
        return max(rating.cloudLow, rating.cloudMid) >= 80 ? 3 : 2
    }

    private var now: Date { event.date.addingTimeInterval(isSunset ? -8 * 60 : 8 * 60) }
    private var sunrise: Date? { bundle.today(at: event.date)?.sunrise ?? (isSunset ? nil : event.date) }
    private var sunset: Date? { bundle.today(at: event.date)?.sunset ?? (isSunset ? event.date : nil) }

    /// Exactly the scene the main page would make of that hour.
    private var scene: SkyScene {
        let rating = event.rating
        // The layers as rated, so what is drawn is what the page says is there.
        var layers = hour
        if let rating {
            layers?.cloudCoverHigh = rating.cloudHigh
            layers?.cloudCoverMid = rating.cloudMid
            layers?.cloudCoverLow = rating.cloudLow
        }
        let reading = CurrentWeather(
            date: now, temperature: 60, apparentTemperature: 60, code: code, isDay: true,
            humidity: hour?.humidity ?? 60, precipitation: 0,
            cloudCover: layers?.cloudCoverTotal ?? 40, pressure: 1013,
            windSpeed: hour?.windSpeed ?? 6, windGust: 0, windDirection: hour?.windDirection ?? 250,
            uvIndex: nil, visibility: rating?.visibility ?? hour?.visibility, dewPoint: nil)
        var scene = SkyScene.make(current: reading, hour: layers, placeID: bundle.place.id,
                                  speedUnit: .mph, precipInInches: false,
                                  now: now, sunrise: sunrise, sunset: sunset)
        // Under a closed deck no sunlight gets in to warm it: it just goes gray.
        let closed = SunEstimate.smooth(0.62, 0.92, scene.coverage)
        scene.lit = SkyPalette.mixHex(scene.lit, 0x7F8896, closed)
        scene.shade = SkyPalette.mixHex(scene.shade, 0x434B5A, closed)
        return scene
    }

    private struct Request: Hashable {
        var haze: Double
        var sunX: Double
    }

    /// The last few, so turning between two events is instant.
    @MainActor private static var made: [Request: CGImage] = [:]

    var body: some View {
        let scene = scene
        let request = Request(haze: haze, sunX: isSunset ? 0.62 : 0.38)
        // The same goes for the air above it.
        let open = 1 - SunEstimate.smooth(0.62, 0.92, scene.coverage)

        ZStack {
            LinearGradient(colors: [Color(hex: 0x4A5364), Color(hex: 0x5E6776), Color(hex: 0x7A818C)],
                           startPoint: .top, endPoint: .bottom)
            if let picture = picture ?? Self.made[request] {
                Image(decorative: picture, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .opacity(open)
                    .transition(.opacity)
            }
            FrameTimeline(fast: scene.hasFall, paused: reduceMotion) { date in
                let t = date.timeIntervalSince(SkyWeatherLayer.epoch) + 40
                SkyWeatherLayer(frame: SkyStage.Frame(scene: scene, travelX: scene.driftX * t,
                                                      travelY: scene.driftY * t, push: scene.slant * t),
                                date: date, still: false)
            }
            // The app's usual scrim, so words hold over the bright end.
            LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.22)],
                           startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: request) {
            if let ready = Self.made[request] { picture = ready; return }
            let made = await Task.detached(priority: .userInitiated) {
                Atmosphere(haze: request.haze).picture(sunElevation: -0.4, sunX: request.sunX)
            }.value
            guard !Task.isCancelled, let made else { return }
            if Self.made.count > 12 { Self.made.removeAll() }
            Self.made[request] = made
            withAnimation(.easeOut(duration: 0.35)) { picture = made }
        }
    }
}
