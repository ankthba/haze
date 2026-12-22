//
//  WeatherScreen.swift
//  Weather
//
//  The scrolling weather experience over the animated sky.
//

import SwiftUI

/// The footer's explanation when the page is not quite what the WeatherNext
/// setting promised: the whole page fell back to Classic Haze, or only the
/// hourly detail came from Open-Meteo because Google's quota for it was used
/// up. The service composes the full sentence, so this prints it as is.
/// Shared with the Mac colophon so both pages say it the same way.
struct SourceNoticeLine: View {
    let notice: String

    var body: some View {
        Text(notice)
            .font(.serif(.caption2))
            .foregroundStyle(.white.opacity(0.7))
            .multilineTextAlignment(.center)
    }
}

struct WeatherScreen: View {
    let bundle: WeatherBundle
    @Bindable var viewModel: WeatherViewModel
    @Binding var showSearch: Bool
    @Binding var showSettings: Bool
    @Binding var showRadar: Bool
    /// Room to leave at the foot for the floating city panel, which now lives
    /// above this screen in the carousel.
    var bottomInset: CGFloat = 0

    @State private var selectedDay: DayForecast?
    @State private var showAlerts = false
    /// On the Duo the controls stand in the status bar's column instead;
    /// the top row keeps only an advisory.
    @Environment(\.controlRailEdge) private var railEdge

    // Pull to refresh, hand-rolled so the indicator can be the app's own sun
    // rather than the system's pinwheel; `.refreshable` gives no way to swap
    // that view out.
    /// How far past its top the page is dragged: the scroll view's own
    /// overscroll, so nothing about the layout (a rotation, a fold, the
    /// insets above the page) can make an ordinary scroll read as a pull.
    @State private var pull: CGFloat = 0
    /// Where the radar preview sits on the page, and how tall the page is:
    /// the bar at the foot deepens its glass while a daytime map, nearly
    /// white, scrolls beneath it.
    @State private var radarCardFrame: CGRect?
    @State private var pageHeight: CGFloat = 0
    @State private var scrollIsIdle = true
    @State private var fingerDown = false
    /// The drag has gone far enough that letting go will refresh.
    @State private var pullArmed = false
    @State private var isRefreshing = false

    /// How far the page must be dragged before letting go reloads.
    private let pullThreshold: CGFloat = 78
    /// The gap held open at the top of the page while the reload runs.
    private let refreshWell: CGFloat = 64
    private let pullSpinnerSize: CGFloat = 44
    /// Coordinate space the drag is measured in.
    private static let pageSpace = "hazePage"

    private var condition: WeatherCondition { bundle.current.condition }

    private var activeAlerts: [WeatherAlert] { bundle.alerts ?? [] }

    /// The sky as it is outside right now, or nil when the dynamic weather
    /// display is switched off in Settings.
    private var skyScene: SkyScene? {
        guard UIPrefs.shared.dynamicWeather else { return nil }
        return SkyScene.make(
            current: bundle.current,
            hour: bundle.hourly.last { $0.date <= Date() },
            placeID: bundle.place.id,
            speedUnit: viewModel.speedUnit,
            precipInInches: viewModel.precipUnit.apiValue(temperatureUnit: viewModel.temperatureUnit) == "inch",
            now: Date(), sunrise: bundle.today?.sunrise, sunset: bundle.today?.sunset)
    }

    /// How deep the foot bar's glass should sit: in step with how much of a
    /// daytime radar map is under it. The bar's band runs from 62pt above
    /// the page's bottom edge to 14pt below it (it sits in the home
    /// indicator's inset); the map starts under the card's label row.
    private var statusBarShade: Double {
        guard bottomInset > 0, bundle.current.isDay, let card = radarCardFrame,
              pageHeight > 0 else { return 0 }
        let barTop = pageHeight - 62
        let barBottom = pageHeight + 14
        let overlap = min(card.maxY, barBottom) - max(card.minY + 30, barTop)
        return 0.34 * max(0, min(1, overlap / 28))
    }

    /// Room held at the top of the page for the floating controls. On the
    /// Duo the row holds only an advisory, so without one it closes up.
    private var topControlsHeight: CGFloat {
        railEdge != nil && activeAlerts.isEmpty ? 4 : 44
    }

    // Rain timing, the brief's prose, and today's rain likelihood are derived
    // once per reading by the view model; computing them here made every
    // frame of a city swipe re-walk the hourly series.
    private var nowcast: RainNowcast? { viewModel.nowcast }
    private var briefText: String { viewModel.briefText }
    private var rainLikelyToday: Bool { viewModel.rainLikelyToday }

    var body: some View {
        ZStack(alignment: .top) {
            SkyBackground(condition: condition,
                          now: Date(),
                          sunrise: bundle.today?.sunrise,
                          sunset: bundle.today?.sunset,
                          scene: skyScene, live: true)

            ScrollView {
                // Lazy so the first frame only builds what's actually on screen.
                // The radar preview in particular stands up a whole MKMapView
                // and starts pulling tiles; below the fold, that shouldn't be
                // competing with the forecast for the launch.
                LazyVStack(spacing: 36) {
                    // The brief rides directly under the hero as one unit, so
                    // the first card arrives a comfortable scroll sooner.
                    VStack(spacing: 14) {
                        CurrentConditionsView(bundle: bundle,
                                              unit: viewModel.temperatureUnit,
                                              nowcastLine: nowcast?.sentence(timezone: bundle.timezone,
                                                                             voice: viewModel.voice,
                                                                             snow: bundle.current.condition.isSnowy))
                        if viewModel.showDailyBrief {
                            DailyBriefCard(text: briefText)
                        }
                    }
                    .padding(.bottom, -6)

                    ForEach(viewModel.cardOrder) { card in
                        homeCard(card)
                    }

                    // Editorial share affordance: a colophon line, not chrome.
                    let page = ForecastShareCard(bundle: bundle, brief: briefText, scene: skyScene)
                    ShareLink(item: page,
                              preview: SharePreview(
                                "\(bundle.place.name): \(Fmt.tempDegree(bundle.current.temperature)), \(condition.description)",
                                image: page)) {
                        HStack(spacing: 7) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 13, weight: .medium))
                            Text("Share today's page")
                                .font(.serif(.subheadline, weight: .medium))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 13)
                        .hazeGlass(Capsule(), frost: 0.14, interactive: true)
                        .contentShape(Capsule())
                    }
                    .simultaneousGesture(TapGesture().onEnded { Haptics.tap() })
                    .padding(.top, 6)

                    Text(Fmt.updatedStamp(bundle.fetchedAt, timezone: bundle.timezone))
                        .font(.serif(.caption))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.top, 4)

                    // When a real instrument supplied the hero numbers, say
                    // which one and how far away. A measured reading and a
                    // modeled one earn different trust, and nothing else on
                    // the page tells them apart.
                    if let observation = bundle.displayedObservation {
                        Text(observation.provenance(
                            usesImperial: viewModel.temperatureUnit == .fahrenheit))
                            .font(.serif(.caption2))
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
                    }

                    // Google's terms want their credit visible near the foot
                    // of the content, so this line stays at the very bottom of
                    // the page. It names the source of the numbers on screen,
                    // not the preference, which can differ mid-switch.
                    VStack(spacing: 6) {
                        Text(bundle.attributionLine)
                            .font(.serif(.caption2))
                            .foregroundStyle(.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                        // A WeatherNext failure falls back to Open-Meteo
                        // inside the same load rather than blanking the
                        // page, and a spent hourly quota borrows only the
                        // hours; either way this says what happened and why.
                        if let notice = bundle.sourceNotice {
                            SourceNoticeLine(notice: notice)
                        }
                    }
                    .padding(.bottom, 8)
                }
                .padding(.horizontal, 22)
                .padding(.top, 12)
                .environment(\.catchesRain, true)
                // The well the sun sits in while a reload runs. It's padding on
                // the content, not a safe-area inset, so opening it never moves
                // the edge the drag is measured against — this outermost frame.
                .padding(.top, isRefreshing ? refreshWell : 0)
                .overlay(alignment: .top) { pullIndicator }
            }
            .scrollIndicators(.hidden)
            .onScrollPhaseChange { _, phase in
                let down = (phase == .tracking || phase == .interacting)
                // A fresh drag starts unarmed; letting go past the mark reloads.
                if down, !fingerDown { pullArmed = false }
                if !down, fingerDown, pullArmed { beginRefresh() }
                fingerDown = down
                scrollIsIdle = (phase == .idle)
                // Nothing fires a geometry change once the page is still, so
                // the last sample of a spring settling would otherwise stand as
                // the resting distance — and it can be most of the threshold.
                // A settled scroll view is not held past its top, by definition.
                if scrollIsIdle, !isRefreshing { pull = 0 }
            }
            // VoiceOver never pulls the page, so it gets the plain verb the
            // system's own refresh control used to supply.
            .accessibilityAction(named: Text("Refresh")) { beginRefresh() }
            .onScrollGeometryChange(for: CGFloat.self) {
                max(0, -($0.contentOffset.y + $0.contentInsets.top))
            } action: { _, overscroll in
                trackPull(overscroll)
            }
            // Reserve room for the floating controls without drawing them inside
            // the scroll view, so the progressive top blur can sit *beneath* the
            // (still-sharp) buttons.
            .safeAreaInset(edge: .top) { Color.clear.frame(height: topControlsHeight) }
            // And room at the foot for the city panel, so the last card can
            // always be scrolled clear of it.
            .safeAreaInset(edge: .bottom) {
                Color.clear.frame(height: bottomInset)
            }

            // The nearest rain, hail and snow fall in front of the page and
            // land on its glass.
            if let skyScene {
                PrecipitationOverlay(scene: skyScene)
                    .ignoresSafeArea()
            }

            // Content eases into a progressive blur at both screen edges: sharp in
            // the middle, dissolving softly into the status bar above and refracting
            // into the sky below (the bottom band hugs the rounded bezel corners).
            //
            // The Duo's outer screen is short, and its controls stand in the
            // rail rather than over the page's ends, so there the bands are
            // only deep enough to soften the screen's edge: the page reads
            // right down to the corners.
            TopScrollBlur(maxRadius: 8, height: railEdge == nil ? 72
                          : (activeAlerts.isEmpty ? 26 : 62))
                .allowsHitTesting(false)

            if railEdge == nil {
                BottomBezelBlur(maxRadius: 8, height: 96, middleDrop: 48)
                    .allowsHitTesting(false)
            } else {
                BottomBezelBlur(maxRadius: 5, height: 40, middleDrop: 14)
                    .allowsHitTesting(false)
            }

            // Floating top controls, kept crisp above the blur.
            topBar
                .environment(\.catchesRain, true)

        }
        .coordinateSpace(.named(Self.pageSpace))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            pageHeight = height
        }
        .preference(key: StatusBarShadeKey.self, value: statusBarShade)
        .animation(.spring(response: 0.45, dampingFraction: 0.85),
                   value: bundle.place.id)
        .colorScheme(.dark)
        // Keep the rain Live Activity in step with the nowcast while the app
        // is in front (starting one requires foreground anyway).
        .onAppear { syncRainActivity() }
        #if DEBUG
        // `-hazePlate "<minutes from sunset>,<cloud %>,<seed>,<width>,<height>,<code>"`:
        // the app's own sky alone, in pixels, for the store's wide artwork.
        .task {
            guard let plate = UserDefaults.standard.string(forKey: "hazePlate") else { return }
            for (i, one) in plate.split(separator: ";").enumerated() {
                let n = one.split(separator: ",").map(String.init)
                guard n.count >= 5, let minutes = Double(n[0]), let cloud = Double(n[1]),
                      let width = Double(n[3]), let height = Double(n[4]) else { continue }
                let rise = Date(timeIntervalSinceReferenceDate: 820_454_400), set = rise.addingTimeInterval(12 * 3600)
                let now = set.addingTimeInterval(minutes * 60), code = n.count > 5 ? Int(n[5]) ?? 2 : 2
                let reading = CurrentWeather(
                    date: now, temperature: 60, apparentTemperature: 60, code: code, isDay: minutes < 0,
                    humidity: 60, precipitation: code > 50 ? 4 : 0, cloudCover: cloud, pressure: 1013, windSpeed: 6, windGust: 8,
                    windDirection: 250, uvIndex: nil, visibility: nil, dewPoint: nil)
                let scene = SkyScene.make(current: reading, hour: nil, placeID: n[2], speedUnit: .mph,
                                          precipInInches: false, now: now, sunrise: rise, sunset: set)
                let sky = SkyBackground(condition: WeatherCondition(code: code, isDay: minutes < 0), now: now,
                                        sunrise: rise, sunset: set, scene: scene, bare: true)
                let renderer = ImageRenderer(content: sky.frame(width: width / 3, height: height / 3))
                renderer.scale = 3
                renderer.isOpaque = true
                try? renderer.uiImage?.pngData()?.write(to: URL.documentsDirectory.appending(path: "plate\(i).png"))
            }
        }
        // `-hazeShareCard`: writes the shared page to Documents to be looked at.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-hazeShareCard") else { return }
            let page = ForecastShareCard(bundle: bundle, brief: briefText, scene: skyScene)
            try? page.renderPNG().write(to: URL.documentsDirectory.appending(path: "share.png"))
        }
        #endif
        .onChange(of: bundle.fetchedAt) { syncRainActivity() }
        .sheet(item: $selectedDay) { day in
            DayDetailView(day: day,
                          bundle: bundle,
                          unit: viewModel.temperatureUnit,
                          speedUnit: viewModel.speedUnit)
                .railSheetRoot()
        }
        .sheet(isPresented: $showAlerts) {
            AlertDetailView(alerts: activeAlerts, timezone: bundle.timezone, sky: bundle)
                .railSheetRoot()
        }
    }

    /// The sun the drag raises: pinned to the top of the page's content, so it
    /// rides down with the rubber band and sits in the well while the reload
    /// runs. Under the finger it's the finger that moves it; once the page is
    /// let go, the clock takes over and it crosses on its own.
    @ViewBuilder
    private var pullIndicator: some View {
        let h = HazeSpinner.height(for: pullSpinnerSize)
        HazeSpinner(size: pullSpinnerSize,
                    phase: isRefreshing ? nil : 0.5 * min(1, pull / pullThreshold))
            // Gated on the finger, not just on the distance: at rest there is
            // nothing to report, so nothing shows, whatever the arithmetic says.
            .opacity(isRefreshing ? 1
                     : fingerDown ? min(1, pull / (pullThreshold * 0.4)) : 0)
            // Pulling, the gap opens *above* the content; refreshing, the well
            // is part of the content and the sun centres inside it.
            .offset(y: isRefreshing ? (refreshWell - h) / 2 : -(pull + h) / 2)
            .animation(.spring(response: 0.32, dampingFraction: 0.82), value: isRefreshing)
    }

    /// How far the top of the page has travelled below where it rests.
    private func trackPull(_ overscroll: CGFloat) {
        pull = overscroll

        guard fingerDown, !isRefreshing else { return }
        if !pullArmed, pull >= pullThreshold {
            pullArmed = true
            Haptics.tap()
        } else if pullArmed, pull < pullThreshold * 0.6 {
            // Dragged back up: the reader changed their mind.
            pullArmed = false
        }
    }

    private func beginRefresh() {
        guard !isRefreshing else { return }
        pullArmed = false
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { isRefreshing = true }
        Task {
            await viewModel.reload(userInitiated: true)
            Haptics.success()
            withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) { isRefreshing = false }
            // The sun is spent: a finger landing on the page next mustn't
            // raise a ghost of it from the last pull's distance.
            pull = 0
            // The spinner is decoration; VoiceOver hears the outcome instead.
            AccessibilityNotification.Announcement(
                "Updated \(Fmt.time(Date(), timezone: bundle.timezone))").post()
        }
    }

    private func syncRainActivity() {
        #if os(iOS)
        RainActivityManager.sync(
            nowcast: nowcast,
            bundle: bundle,
            usesInches: viewModel.precipUnit
                .apiValue(temperatureUnit: viewModel.temperatureUnit) == "inch")
        #endif
    }

    /// One reorderable block of the main screen, in the user's chosen order.
    @ViewBuilder
    private func homeCard(_ card: WeatherViewModel.HomeCard) -> some View {
        switch card {
        case .hourly:
            HourlyForecastCard(bundle: bundle)
        case .trend:
            // The dedicated rain card rides with the trend chart; it only
            // appears when there's a real chance today, and when it does the
            // precip underlay is dropped from the trend so rain isn't shown twice.
            if viewModel.showTrendCard {
                TemperatureTrendCard(bundle: bundle, accent: condition.accent,
                                     showPrecip: !rainLikelyToday)
            }
            if rainLikelyToday {
                PrecipChanceCard(bundle: bundle)
            }
        case .daily:
            DailyForecastCard(bundle: bundle, accent: condition.accent) { day in
                selectedDay = day
            }
        case .radar:
            if viewModel.showRadarPreview {
                RadarPreviewCard(place: bundle.place,
                                 accent: condition.accent,
                                 isDay: bundle.current.isDay) {
                    showRadar = true
                }
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named(Self.pageSpace))
                } action: { frame in
                    radarCardFrame = frame
                }
                .onDisappear { radarCardFrame = nil }
            }
        case .details:
            DetailsSection(bundle: bundle,
                           unit: viewModel.temperatureUnit,
                           speedUnit: viewModel.speedUnit,
                           showWindCompass: viewModel.showWindCompass,
                           showSunCard: viewModel.showSunCard,
                           voice: viewModel.voice)
        }
    }

    private var topBar: some View {
        HStack {
            if railEdge == nil {
                Button {
                    showSearch = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(CardButtonStyle())
                .accessibilityLabel("Locations")
            }

            // An advisory takes the whole span between the controls, at the
            // same height and in the same family, rather than pushing the page
            // down or shrink-wrapping to its text.
            if !activeAlerts.isEmpty {
                AlertPill(alerts: activeAlerts) { showAlerts = true }
                    .padding(.horizontal, 10)
            } else {
                Spacer()
            }

            if railEdge == nil {
                Button {
                    showRadar = true
                } label: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(CardButtonStyle())
                .accessibilityLabel("Precipitation radar")

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(CardButtonStyle())
                .accessibilityLabel("Settings")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22)
        .padding(.top, 4)
    }
}

/// The foot bar's glass depth, which the page knows from what's under it.
struct StatusBarShadeKey: PreferenceKey {
    static let defaultValue: Double = 0
    static func reduce(value: inout Double, nextValue: () -> Double) {
        value = max(value, nextValue())
    }
}
