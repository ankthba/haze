//
//  ContentView.swift
//  Weather
//
//  The iPhone (and narrow iPad) root: shows the weather screen, loading,
//  and error states, and hosts the search & settings sheets.
//

import SwiftUI
import Combine

struct ContentView: View {
    /// Owned by the app, so the iPad can hand the same one to the wide layout
    /// when its window grows past phone width.
    @Bindable var viewModel: WeatherViewModel
    /// The wide layout's window state. Settings, the radar and the sun page
    /// are kept there rather than here, so whatever is open stays open when
    /// the window crosses into the wide layout and back: an iPhone Duo
    /// opened or closed, an iPad window resized. The panel the wide layout
    /// shows beside the page is the sheet or cover this page shows over it.
    @Bindable var windows: MacWindows
    @State private var showSearch = false

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The iPhone Duo's status bar column, where every control stands.
    @Environment(\.controlRailEdge) private var railEdge
    /// How far the page steps down from a bare top edge: the Duo stands its
    /// status bar in a column at the side, so nothing else holds the top
    /// of the page out of the screen's rounded corners.
    @State private var topClearance: CGFloat = 0
    /// The foot bar deepens over a daytime radar map scrolling under it.
    @State private var statusBarShade: Double = 0

    /// Screen metrics, refreshed on rotation and whenever the window changes
    /// size. Reading the window hierarchy inside a body is both wasteful and
    /// stale after the device turns or folds.
    private var metrics: ScreenMetrics { .shared }

    /// The window has just grown into the wide layout (a Duo opened, an iPad
    /// window widened) and this page is on its way out. Its sheets are torn
    /// down with it, and SwiftUI writes "closed" through their bindings as
    /// they go; those writes must not close what the wide layout is about to
    /// show as a panel or a card.
    private var isLeavingForWideLayout: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }

    private var showSettings: Binding<Bool> { panelBinding(.settings) }
    private var showRadar: Binding<Bool> { panelBinding(.radar) }
    /// The sun page, whether it was opened here or as the opened Duo's far
    /// page before the phone was closed.
    private var showSunEvents: Binding<Bool> {
        Binding(
            get: { windows.showSunEvents || windows.panel == .sun },
            set: { isOpen in
                if isOpen {
                    windows.showSunEvents = true
                } else if !isLeavingForWideLayout {
                    windows.showSunEvents = false
                    if windows.panel == .sun { windows.panel = nil }
                }
            })
    }

    /// Open as a sheet is open as a panel; closing it only closes it if it's
    /// still the one showing.
    private func panelBinding(_ which: MacWindows.Panel) -> Binding<Bool> {
        Binding(
            get: { windows.panel == which },
            set: { isOpen in
                if isOpen {
                    windows.panel = which
                } else if windows.panel == which, !isLeavingForWideLayout {
                    windows.panel = nil
                }
            })
    }

    /// The bar earns its place when there's a way home to offer, or a sky
    /// event to report. On the Duo both stand in the rail instead.
    private var showsStatusBar: Bool { viewModel.bundle != nil && railEdge == nil }

    var body: some View {
        ZStack {
            switch viewModel.phase {
            case .idle where viewModel.bundle == nil,
                 .loading where viewModel.bundle == nil:
                LoadingView(place: viewModel.selectedPlace) { showSearch = true }
            case .failed(let message) where viewModel.bundle == nil:
                ErrorView(message: message) {
                    Task { await viewModel.bootstrap() }
                } onSearch: {
                    showSearch = true
                } onSettings: {
                    // The switch that's off is the phone's, not ours.
                    if Connection.shared.problem == .mobileDataOff,
                       let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    } else {
                        windows.panel = .settings
                    }
                }
            default:
                if let bundle = viewModel.bundle {
                    ZStack(alignment: .bottom) {
                        WeatherScreen(bundle: bundle,
                                      viewModel: viewModel,
                                      showSearch: $showSearch,
                                      showSettings: showSettings,
                                      showRadar: showRadar,
                                      bottomInset: showsStatusBar ? 104 : 0)
                            // Covered by a page with a sky of its own.
                            .environment(\.weatherPaused, viewModel.showsWhatsNew)

                        if showsStatusBar {
                            BottomStatusBar(
                                bundle: bundle,
                                homeSummary: viewModel.isShowingDeviceLocation
                                    ? nil : viewModel.deviceSummary,
                                onReturnHome: {
                                    Task { await viewModel.useCurrentLocation() }
                                },
                                onSunTap: { kind in
                                    windows.openSun(kind)
                                })
                            // Same inset on the sides as the corner radius is
                            // measured from; the bottom value is measured from
                            // the *physical* edge, since bottom-aligned inside
                            // the safe area leaves it a whole home-indicator
                            // (34pt on a 14 Pro) too high.
                            .environment(\.glassShade, statusBarShade)
                            // Out in the weather like the page: rain breaks
                            // on its top edge and snow lies along it.
                            .environment(\.catchesRain, true)
                            .animation(.easeOut(duration: 0.2), value: statusBarShade)
                            .padding(.horizontal, BottomStatusBar.inset)
                            .padding(.bottom, BottomStatusBar.bottomGap - metrics.bottomSafeInset)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        // Snow that slides off a drift falls in front of
                        // everything, the bar included.
                        PrecipitationFrontOverlay()
                    }
                    .onPreferenceChange(StatusBarShadeKey.self) { statusBarShade = $0 }
                    .animation(.spring(response: 0.4, dampingFraction: 0.85),
                               value: viewModel.isShowingDeviceLocation)
                    .transition(.opacity)
                } else {
                    LoadingView(place: viewModel.selectedPlace) { showSearch = true }
                }
            }
        }
        .safeAreaPadding(.top, topClearance)
        // Outside the clearance: the rail hangs from the status bar itself.
        .controlRailHost { items in
            if viewModel.bundle != nil {
                RailButton(symbol: "mappin.and.ellipse", label: "Locations") {
                    showSearch = true
                }
                if !viewModel.isShowingDeviceLocation, let home = viewModel.deviceSummary {
                    RailButton(symbol: "location.fill",
                               label: "Back to \(home.place.name), \(Fmt.tempDegree(home.temperature))") {
                        Task { await viewModel.useCurrentLocation() }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
                RailButton(symbol: "dot.radiowaves.left.and.right",
                           label: "Precipitation radar") {
                    windows.panel = .radar
                }
                RailButton(symbol: "gearshape.fill", label: "Settings") {
                    windows.panel = .settings
                }
                if !items.isEmpty {
                    RailDivider()
                    RailButtons(items: items)
                }
            }
        } foot: {
            if let bundle = viewModel.bundle {
                RailSunPill(bundle: bundle) { kind in windows.openSun(kind) }
            }
        }
        // Folding or unfolding a foldable, or resizing a split, changes the
        // window without turning the device, so no rotation is announced;
        // the bar's foot would keep the old screen's home-indicator inset.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
            metrics.refresh()
        }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets in
            // Only the Duo leaves the top edge bare on purpose; a Face ID
            // iPhone on its side has no top inset either, and needs none.
            topClearance = railEdge != nil && insets.top < 1
                && max(insets.leading, insets.trailing) > 1 ? 15 : 0
        }
        // The whole app (sheets included) follows the in-app text-size setting;
        // custom serif fonts scale because they're all `relativeTo:` a text
        // style. On "Auto" the environment passes through untouched, so the
        // system setting, accessibility sizes included, applies as-is.
        .transformEnvironment(\.dynamicTypeSize) { size in
            if let override = viewModel.textSize.dynamicTypeSize { size = override }
        }
        .fullScreenCover(isPresented: Binding(
            get: { !viewModel.hasOnboarded },
            set: { viewModel.hasOnboarded = !$0 }
        )) {
            OnboardingView(
                viewModel: viewModel,
                onUseLocation: {
                    viewModel.useDeviceLocation = true
                    await viewModel.useCurrentLocation()
                },
                onChooseCity: { showSearch = true },
                onFinish: viewModel.finishIntro)
        }
        .animation(.easeInOut(duration: 0.5), value: viewModel.bundle?.place.id)
        // Screenshot/automation hooks: land on a sheet once the forecast is up.
        .onChange(of: viewModel.bundle == nil) { _, isNil in
            // The radar cover draws from the forecast; with none (a switch to
            // a place with nothing cached) it would be a black screen with no
            // way out.
            if isNil, windows.panel == .radar { windows.panel = nil }
            guard !isNil else { return }
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-openSunEvents") { windows.openSun(.sunset) }
            if ProcessInfo.processInfo.arguments.contains("-openLocations") { showSearch = true }
            if arguments.contains("-openSettings") { windows.panel = .settings }
            if arguments.contains("-openRadar") { windows.panel = .radar }
        }
        .task {
            metrics.refresh()
            // Adopt anything iCloud already has before the first fetch, then
            // keep listening for pushes from other devices.
            CloudSync.start { viewModel.adoptCloudChanges() }
            if viewModel.bundle == nil {
                await viewModel.bootstrap()
            }
        }
        // Refresh whenever the app returns to the foreground; when showing the
        // device location this re-resolves the location itself, so arriving in
        // a new city never leaves yesterday's city on screen.
        // "Open the radar" via Siri/Shortcuts leaves a note that's consumed
        // only once a bundle exists: on a cold start the intent's perform()
        // can run *after* the scene goes active, and presenting the radar
        // cover with no bundle would show an undismissable blank screen. The
        // bundle-arrival hook below catches both orderings.
        .onChange(of: viewModel.bundle?.place.id) { consumePendingRadarIfReady() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                consumePendingRadarIfReady()
                if viewModel.bundle != nil {
                    Task { await viewModel.refresh() }
                } else {
                    viewModel.recoverIfFailed()
                }
            }
            // Keep the background rain/alert check queued while we're away.
            if phase == .background {
                RainAlertsService.scheduleNextCheck()
            }
        }
        // And on a timer while it stays open (silent, no spinner).
        // Silent periodic refresh at the user-chosen interval; the task restarts
        // whenever the interval setting changes.
        .task(id: viewModel.refreshMinutes) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double(viewModel.refreshMinutes) * 60))
                guard !Task.isCancelled, viewModel.bundle != nil else { continue }
                await viewModel.refresh()
            }
        }
        // Settings, the radar and the sun page share one slot; switching
        // between them straight away goes through `present` above.
        .onChange(of: windows.panel) { old, new in
            guard let new, !isLeavingForWideLayout else { return }
            if let old, old != new {
                windows.panel = nil
                present(new, afterDismissal: true)
            } else if showSearch {
                showSearch = false
                windows.panel = nil
                present(new, afterDismissal: true)
            }
        }
        // The iPad's menu bar, in the phone layout: Find a City opens the
        // search sheet, and Advisories the advisories.
        .onChange(of: windows.searchFocusRequest) {
            // Meant for the wide layout's column; here it's the search sheet.
            windows.wantsSearchFocus = false
            guard windows.panel != nil else {
                showSearch = true
                return
            }
            // One presentation at a time: the open one leaves first.
            windows.panel = nil
            Task {
                try? await Task.sleep(for: .milliseconds(550))
                showSearch = true
            }
        }
        .sheet(isPresented: Binding(
            get: { windows.showAlerts },
            set: { if $0 || !isLeavingForWideLayout { windows.showAlerts = $0 } })) {
            AlertDetailView(alerts: viewModel.bundle?.alerts ?? [],
                            timezone: viewModel.bundle?.timezone ?? .current,
                            sky: viewModel.bundle)
                .railSheetRoot()
        }
        .onChange(of: viewModel.bundle == nil, initial: true) { _, isNil in
            // Not over something already open (the radar, asked for by Siri):
            // it keeps for the next launch.
            if !isNil, windows.panel == nil, !showSearch, !windows.showSunEvents,
               !windows.showAlerts, !isLeavingForWideLayout { viewModel.offerWhatsNew() }
        }
        .sheet(isPresented: Binding(
            get: { viewModel.showsWhatsNew },
            set: { if $0 || !isLeavingForWideLayout { viewModel.showsWhatsNew = $0 } })) {
            WhatsNewView { viewModel.showsWhatsNew = false }
                .railSheetRoot()
        }
        .sheet(isPresented: $showSearch) {
            LocationSearchView(viewModel: viewModel)
                .railSheetRoot()
        }
        .sheet(isPresented: showSettings) {
            SettingsView(viewModel: viewModel)
                .railSheetRoot()
        }
        .sheet(isPresented: showSunEvents) {
            if let bundle = viewModel.bundle {
                SunEventsView(bundle: bundle, unit: viewModel.temperatureUnit,
                              initialKind: windows.sunEventsKind, voice: viewModel.voice)
                    .railSheetRoot()
            }
        }
        .fullScreenCover(isPresented: showRadar) {
            if let bundle = viewModel.bundle {
                RadarView(place: bundle.place,
                          timezone: bundle.timezone,
                          accent: bundle.current.condition.accent,
                          isDay: bundle.current.isDay)
                    // A new city is a new map, framed on it, with no stale
                    // reset button.
                    .id(bundle.place.id)
                    .railSheetRoot()
            }
        }
    }

    private func consumePendingRadarIfReady() {
        guard viewModel.bundle != nil,
              UserDefaults.standard.bool(forKey: OpenRadarIntent.pendingKey) else { return }
        UserDefaults.standard.set(false, forKey: OpenRadarIntent.pendingKey)
        if showSearch {
            showSearch = false
            present(.radar, afterDismissal: true)
        } else {
            windows.panel = .radar
        }
    }

    /// One presentation at a time. Going straight from one to another (a
    /// menu key, Siri, a sheet still up) dismisses the first and presents the
    /// second in the same update, and the second never appears; so the new
    /// one waits for the old one to leave.
    private func present(_ panel: MacWindows.Panel, afterDismissal: Bool) {
        guard afterDismissal else {
            windows.panel = panel
            return
        }
        Task {
            try? await Task.sleep(for: .milliseconds(550))
            if windows.panel == nil, !showSearch { windows.panel = panel }
        }
    }
}

// MARK: - Loading

/// The forecast page's own layout, waiting: the hero sits where
/// `WeatherScreen` puts it.
private struct LoadingView: View {
    let place: Place?
    let onSearch: () -> Void
    @Environment(\.controlRailEdge) private var railEdge
    @State private var isSlow = false

    var body: some View {
        ZStack(alignment: .top) {
            LoadingSky(place: place)
            LoadingHero(place: place)
                .padding(.horizontal, 22)
                // Its own margin, the controls' row, and the 8 a safe-area
                // inset adds below what it holds.
                .padding(.top, 12 + (railEdge == nil ? 44 : 4) + 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Along with the hero's word that this is taking a while, a way on.
        .overlay(alignment: .bottom) {
            if isSlow {
                Button(action: onSearch) {
                    Text("Choose a City")
                        .font(.serif(.body, weight: .medium))
                        .underline()
                        .padding(16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.9))
                .padding(.bottom, 24)
                .transition(.opacity)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.4)) { isSlow = true }
        }
        .colorScheme(.dark)
    }
}

// MARK: - Error

private struct ErrorView: View {
    let message: String
    let onRetry: () -> Void
    let onSearch: () -> Void
    /// Settings is where a forecast source or its key gets fixed, so the
    /// failure screen offers the door instead of leaving the reader stranded.
    let onSettings: () -> Void

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(hex: 0x2A2030), Color(hex: 0x0B1020)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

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
                    .padding(.horizontal, 40)

                // The failure state keeps the app's serif voice, because this is the
                // one screen a user sees when things break.
                HStack(spacing: 12) {
                    Button(action: onRetry) {
                        Text("Try again")
                            .font(.serif(.body, weight: .medium))
                            // The prominent pill takes the white tint, and
                            // the label would otherwise be white on white.
                            .foregroundStyle(Color(hex: 0x0B1020))
                    }
                    .buttonStyle(.borderedProminent)
                    Button(action: onSearch) {
                        Text("Search a city")
                            .font(.serif(.body, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                }
                .tint(.white)
                .padding(.top, 6)

                // Quieter than the pills: a footnote link, the way Settings
                // sets "Get a key".
                Button(action: onSettings) {
                    Text("Settings")
                        .font(.serif(.subheadline, weight: .medium))
                        .underline()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.7))
                .padding(.top, 4)
            }
        }
        .colorScheme(.dark)
    }
}

#Preview {
    ContentView(viewModel: WeatherViewModel(), windows: MacWindows())
}
