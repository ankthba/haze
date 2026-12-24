//
//  MacRootView.swift
//  HazeMac
//
//  Root of the main window: the intro until it's been seen, then the locations
//  column beside the page, both on one sky. Owns the app's lifecycle beats
//  (first fetch, iCloud adoption, the refresh timer, the rain check the iPhone
//  runs in the background) and the sheets that menu commands can summon.
//
//  The iPad, at full width, is this same window: the locations column, the
//  spread, the panel, the floating cards. Only the parts that belong to a
//  Mac window (the traffic lights, the title bar) stay on the Mac; the iPad
//  keeps the iPhone's background rain check and Siri's radar shortcut.
//

import SwiftUI

struct MacRootView: View {
    @Bindable var viewModel: WeatherViewModel
    @Bindable var windows: MacWindows

    @State private var summaries = PlaceSummaries()
    @State private var cards = CardPresenter()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.controlRailEdge) private var railEdge

    static let sidebarWidth: CGFloat = 272

    /// The same stamp the view model caches under, source included, so the
    /// sidebar reads the page's own cached forecasts instead of refetching.
    private var units: WeatherCache.Units {
        WeatherCache.Units(temperature: viewModel.temperatureUnit,
                           speed: viewModel.speedUnit,
                           precip: viewModel.precipUnit,
                           source: viewModel.effectiveSource)
    }

    /// Before the first forecast lands the window wears the app's day sky.
    /// Where the sun is over a place whose forecast hasn't come yet.
    private var waitingSun: (isUp: Bool, rise: Date?, set: Date?) {
        LoadingSky.sun(at: Date(), over: viewModel.selectedPlace)
    }

    private var skyCondition: WeatherCondition {
        viewModel.bundle?.current.condition ?? WeatherCondition(code: 0, isDay: waitingSun.isUp)
    }

    private var skyScene: SkyScene? {
        guard UIPrefs.shared.dynamicWeather, let bundle = viewModel.bundle else { return nil }
        return SkyScene.make(
            current: bundle.current,
            hour: bundle.hourly.last { $0.date <= Date() },
            placeID: bundle.place.id,
            speedUnit: viewModel.speedUnit,
            precipInInches: viewModel.precipUnit.apiValue(temperatureUnit: viewModel.temperatureUnit) == "inch",
            now: Date(), sunrise: bundle.today?.sunrise, sunset: bundle.today?.sunset)
    }

    var body: some View {
        ZStack {
            if viewModel.hasOnboarded {
                // One sky under both columns, so the hairline between them is
                // a fold in the page rather than a seam between two apps.
                SkyBackground(condition: skyCondition,
                              now: Date(),
                              sunrise: viewModel.bundle == nil ? waitingSun.rise : viewModel.bundle?.today?.sunrise,
                              sunset: viewModel.bundle == nil ? waitingSun.set : viewModel.bundle?.today?.sunset,
                              scene: skyScene, live: true,
                              hold: viewModel.bundle == nil)

                GeometryReader { geo in
                    // Every column gets an explicit width from the window, so
                    // the three of them can never disagree about who owns the
                    // space, and opening a panel animates as a plain resize.
                    // A panel that would leave the page thinner than a phone
                    // simply takes the page instead.
                    //
                    // An iPhone Duo opened like a book has a hinge down the
                    // middle, and there the columns meet on it instead: the
                    // locations or the hero on the near page, the page or the
                    // panel on the far one, so no line of type ever lies
                    // across the fold and every hairline falls in it.
                    #if os(iOS)
                    let hinge = Self.hinge(in: geo)
                    let controlsWidth = Self.windowControlsWidth(geo)
                    #else
                    let hinge: CGFloat? = nil
                    #endif
                    let sidebarWidth = hinge ?? Self.sidebarWidth
                    let sidebar: CGFloat = windows.sidebarVisible ? sidebarWidth : 0
                    let pageWidth = geo.size.width - sidebar
                    let panelColumn = hinge.map { geo.size.width - $0 } ?? MacPanel.width
                    // With the locations on the near page, the far page is too
                    // narrow to share, so the panel takes it.
                    let canCollapse = hinge != nil ? !windows.sidebarVisible
                        : pageWidth - MacPanel.width >= 420
                    let expanded = windows.panel != nil && (windows.panelExpanded || !canCollapse)
                    let panelWidth: CGFloat = windows.panel == nil ? 0
                        : (expanded ? pageWidth : panelColumn)
                    let detailWidth = pageWidth - panelWidth

                    // The opened Duo stands its status bar in a column at the
                    // side and leaves the top edge bare. Nothing holds the
                    // controls off it the way the iPad's status bar and the
                    // Mac's title bar do, so every column's top row would sit
                    // in the screen's rounded corners: it steps down as far
                    // as it steps in. And the outer columns run on under the
                    // side insets, as a page runs under the status bar,
                    // rather than stopping short and leaving a strip of sky.
                    let insets = geo.safeAreaInsets
                    let topClearance: CGFloat =
                        insets.top < 1 && max(insets.leading, insets.trailing) > 1 ? 15 : 0
                    // The page's own type stops at the rail's column, where
                    // every control stands: a sideways-scrolling row never
                    // runs on under a button. A panel's backdrop (the radar's
                    // map) still runs on beneath it, as the sky does.
                    let leadingBleed = railEdge == .leading ? 0 : insets.leading
                    let trailingBleed = railEdge == .trailing ? 0 : insets.trailing
                    let rightToLeft = layoutDirection == .rightToLeft
                    let detailIsFirst = !windows.sidebarVisible
                    let panelIsFirst = expanded && !windows.sidebarVisible

                    HStack(spacing: 0) {
                        if windows.sidebarVisible {
                            MacSidebar(viewModel: viewModel, summaries: summaries, windows: windows)
                                .frame(width: sidebarWidth)
                                .environment(\.catchesRain, true)
                                .transition(.move(edge: .leading).combined(with: .opacity))
                        }
                        if !expanded {
                            MacDetail(viewModel: viewModel, windows: windows)
                                .frame(width: detailWidth)
                                .environment(\.catchesRain, true)
                                .clipShape(ColumnClip(
                                    leadingBleed: detailIsFirst ? leadingBleed : 0,
                                    trailingBleed: windows.panel == nil ? trailingBleed : 0,
                                    rightToLeft: rightToLeft))
                                .transition(.opacity)
                                // The page starts at the window's leading edge
                                // only with the locations folded away.
                                .environment(\.pageHinge, windows.sidebarVisible ? nil : hinge)
                        }
                        if let panel = windows.panel {
                            MacPanel(viewModel: viewModel, windows: windows, panel: panel,
                                     isExpanded: expanded, canCollapse: canCollapse)
                                .frame(width: panelWidth)
                                .clipShape(ColumnClip(
                                    leadingBleed: panelIsFirst ? insets.leading : 0,
                                    trailingBleed: insets.trailing,
                                    rightToLeft: rightToLeft))
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
                    .safeAreaPadding(.top, topClearance)
                    .animation(UIPrefs.shared.reduceMotion ? nil
                               : .spring(response: 0.4, dampingFraction: 0.9),
                               value: windows.sidebarVisible)
                    .animation(UIPrefs.shared.reduceMotion ? nil
                               : .spring(response: 0.4, dampingFraction: 0.9),
                               value: windows.panel)
                    .animation(UIPrefs.shared.reduceMotion ? nil
                               : .spring(response: 0.4, dampingFraction: 0.9),
                               value: expanded)
                    #if os(iOS)
                    .onChange(of: controlsWidth, initial: true) { _, width in
                        windows.windowControlsWidth = width
                    }
                    #endif
                }
                #if os(macOS)
                // The columns own the top row themselves (the traffic lights
                // sit on it); nothing is held back for a title bar.
                .ignoresSafeArea(.container, edges: .top)
                #endif

                // The nearest rain, hail and snow fall in front of the window
                // and land on its glass, as they do on the phone's page.
                if let skyScene {
                    PrecipitationOverlay(scene: skyScene, drawsFront: true)
                        .ignoresSafeArea()
                }

            } else {
                intro
            }
        }
        .pausesWeatherWhenHidden()
        #if os(macOS)
        .background(WindowChrome())
        #endif
        .colorScheme(.dark)
        // The whole app is white type on a sky: sheets, menus, and the
        // Settings window all keep to the dark appearance so the chrome agrees.
        .preferredColorScheme(.dark)
        // The in-app text-size setting; custom serif fonts scale because
        // they're all `relativeTo:` a text style.
        .transformEnvironment(\.dynamicTypeSize) { size in
            if let override = viewModel.textSize.dynamicTypeSize { size = override }
        }
        .task {
            CloudSync.start { viewModel.adoptCloudChanges() }
            if viewModel.bundle == nil {
                await viewModel.bootstrap()
            }
            await refreshSummaries()
        }
        // Silent periodic refresh at the user-chosen interval; the task
        // restarts whenever the interval setting changes. The rain and
        // advisory check rides along: on the iPhone it runs as a background
        // task, and a Mac app that's open is its own background.
        .task(id: viewModel.refreshMinutes) {
            #if os(macOS)
            // The page's own refresh and the rain check outlive this window
            // (the menu bar keeps the app running); only the column's
            // summaries stop with it.
            RefreshClock.start(viewModel)
            #endif
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double(viewModel.refreshMinutes) * 60))
                guard !Task.isCancelled, viewModel.bundle != nil else { continue }
                #if os(iOS)
                await viewModel.refresh()
                #endif
                await refreshSummaries()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                #if os(iOS)
                consumePendingRadarIfReady()
                #endif
                if viewModel.bundle != nil {
                    Task { await viewModel.refresh() }
                } else {
                    viewModel.recoverIfFailed()
                }
            }
            #if os(iOS)
            // The iPad, like the iPhone, checks for rain from the background.
            if phase == .background {
                RainAlertsService.scheduleNextCheck()
            }
            #endif
        }
        #if os(iOS)
        // On the opened Duo the sun page takes the far page rather than
        // floating as a card; a card already up when it opened moves there.
        .onChange(of: railEdge != nil, initial: true) { _, hasRail in
            windows.sunOpensAsPanel = hasRail
            if hasRail, windows.showSunEvents {
                windows.showSunEvents = false
                windows.panel = .sun
            }
        }
        .onDisappear { windows.sunOpensAsPanel = false }
        .onChange(of: viewModel.bundle?.place.id) { consumePendingRadarIfReady() }
        #endif
        // Screenshot/automation hooks, the wide layout's siblings of the
        // iPhone's: land on a panel or a card once the forecast is up.
        .onChange(of: viewModel.bundle == nil) { _, isNil in
            guard !isNil else { return }
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-openSettings") { windows.panel = .settings }
            if arguments.contains("-openRadar") { windows.panel = .radar }
            if arguments.contains("-hideLocations") { windows.sidebarVisible = false }
            if arguments.contains("-showLocations") { windows.sidebarVisible = true }
            if arguments.contains("-openSunEvents") {
                // Once the page has settled on the place it's opening to, not
                // on the cached page that stands in for it first.
                Task {
                    try? await Task.sleep(for: .seconds(4))
                    windows.openSun(.sunset)
                }
            }
        }
        // A card is about one place: when the page moves to another (a pick
        // in the column, ⌘1 to ⌘9), it goes, rather than staying up over the
        // new city with the old one's numbers.
        .onChange(of: viewModel.bundle?.place.id) { old, new in
            guard old != nil, old != new, cards.card != nil else { return }
            cards.dismissCurrent()
        }
        .onChange(of: viewModel.savedPlaces) {
            Task { await refreshSummaries() }
        }
        // A station reading lands under the same fetch stamp, so the stamp
        // alone would miss it: the sidebar row must move when the page does.
        .onChange(of: viewModel.bundle.map {
            "\($0.fetchedAt.timeIntervalSince1970)|\($0.current.temperature)|\($0.current.code)"
        }) {
            if let bundle = viewModel.bundle {
                summaries.note(bundle, unit: viewModel.temperatureUnit)
            }
        }
        .onChange(of: viewModel.temperatureUnit) {
            Task { await refreshSummaries(force: true) }
        }
        .onChange(of: viewModel.effectiveSource) {
            Task { await refreshSummaries(force: true) }
        }
        .hazeSheet(isPresented: $windows.showSunEvents) { close in
            if let bundle = viewModel.bundle {
                SunEventsView(bundle: bundle, unit: viewModel.temperatureUnit,
                              initialKind: windows.sunEventsKind, voice: viewModel.voice,
                              onClose: close)
            }
        }
        .hazeSheet(isPresented: $windows.showAlerts) { close in
            AlertDetailView(alerts: viewModel.bundle?.alerts ?? [], onClose: close,
                            timezone: viewModel.bundle?.timezone ?? .current,
                            sky: viewModel.bundle)
        }
        .hazeSheet(isPresented: $viewModel.showsWhatsNew) { close in
            WhatsNewView(onClose: close)
        }
        .onChange(of: viewModel.bundle == nil, initial: true) { _, isNil in
            if !isNil, windows.panel == nil, cards.card == nil { viewModel.offerWhatsNew() }
        }
        // The cards themselves, over a blur of the whole window.
        .overlay { MacCardOverlay(presenter: cards) }
        // The iPhone Duo's rail, over even the cards: with one up it holds
        // only the way out of it.
        .controlRailHost { items in
            if viewModel.hasOnboarded {
                railButtons(panelItems: items)
            }
        } foot: {
            if viewModel.hasOnboarded, cards.card == nil, let bundle = viewModel.bundle {
                RailSunPill(bundle: bundle) { kind in windows.openSun(kind) }
                    .transition(.opacity)
            }
        }
        .environment(\.cardPresenter, cards)
    }

    /// The sidebar's WeatherNext readings may come from a stored Google
    /// snapshot as old as the refresh interval: that is the same window the
    /// page itself accepts, so the two never disagree about freshness, and a
    /// sidebar pass after a unit change or a relaunch costs no Google calls.
    private func refreshSummaries(force: Bool = false) async {
        await summaries.refresh(places: viewModel.savedPlaces, units: units, force: force,
                                snapshotMaxAge: TimeInterval(viewModel.refreshMinutes * 60))
    }

    /// The page's controls, the open panel's after a rule, or with a card up
    /// only the card's close.
    @ViewBuilder
    private func railButtons(panelItems: [RailItem]) -> some View {
        if cards.card != nil {
            RailButton(symbol: "xmark", label: "Close") { cards.dismissCurrent() }
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
        } else {
            RailButton(symbol: "mappin.and.ellipse", label: "Locations",
                       isOn: windows.sidebarVisible) {
                windows.sidebarVisible.toggle()
            }
            RailButton(symbol: "dot.radiowaves.left.and.right", label: "Precipitation radar",
                       isOn: windows.panel == .radar) {
                if viewModel.bundle != nil { windows.toggle(.radar) }
            }
            RailButton(symbol: "gearshape.fill", label: "Settings",
                       isOn: windows.panel == .settings) {
                windows.toggle(.settings)
            }
            if !panelItems.isEmpty {
                RailDivider()
                RailButtons(items: panelItems)
            }
        }
    }

    #if os(iOS)
    /// On iPadOS 26 a resizable window carries its controls in the top-leading
    /// corner; the geometry reports how much of that corner they take. Full
    /// screen, and older systems, report none.
    private static func windowControlsWidth(_ geo: GeometryProxy) -> CGFloat {
        if #available(iOS 26.0, *) {
            let corner = geo.containerCornerInsets.topLeading
            // A plain rounded display corner comes back too; only a corner
            // wider than it is tall is a row of controls.
            return corner.width > corner.height + 8 ? corner.width + 10 : 0
        }
        return 0
    }

    /// The hinge's distance from the columns' leading edge, when a foldable
    /// opened like a book has one running down the window. The system reports
    /// it as a division region, there whether the phone lies flat or is bent
    /// (it is only "active" bent), and the columns meet on it either way so
    /// the page never jumps as the phone opens. Held tall, the hinge runs
    /// across instead and the page simply scrolls over it. Region frames
    /// mirror right to left, so this is always measured from the side the
    /// columns start on.
    ///
    /// The Duo shipped with iOS 27.1, so nothing earlier has a hinge; and a
    /// toolchain older than the 27.1 SDK can't name the API, so it builds
    /// without it.
    private static func hinge(in geo: GeometryProxy) -> CGFloat? {
        #if DEBUG
        // `-hazeHinge`: the fold down the middle of the screen, for a
        // simulator that reports none.
        if ProcessInfo.processInfo.arguments.contains("-hazeHinge") {
            let insets = geo.safeAreaInsets
            return (geo.size.width + insets.leading + insets.trailing) / 2 - insets.leading
        }
        #endif
        #if canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            let regions = geo.reservedRegions(kind: .division, options: .includeInactive)
            if let hinge = regions.first(where: { $0.frame.height > $0.frame.width }),
               hinge.frame.midX > 0, hinge.frame.midX < geo.size.width {
                return hinge.frame.midX
            }
        }
        #endif
        return nil
    }

    /// "Open the radar" from Siri or Shortcuts, as on the iPhone: consumed
    /// once there is a forecast to put under it.
    private func consumePendingRadarIfReady() {
        guard viewModel.bundle != nil,
              UserDefaults.standard.bool(forKey: OpenRadarIntent.pendingKey) else { return }
        UserDefaults.standard.set(false, forKey: OpenRadarIntent.pendingKey)
        windows.panel = .radar
    }
    #endif

    private var intro: some View {
        OnboardingView(
            viewModel: viewModel,
            onUseLocation: {
                viewModel.useDeviceLocation = true
                await viewModel.useCurrentLocation()
            },
            onChooseCity: {
                // The column needs a moment to exist before it can take focus.
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    windows.requestSearchFocus()
                }
            },
            onFinish: viewModel.finishIntro)
    }
}

/// Clips a column at its sides only. A panel's sky and the radar's map run on
/// under the iPad's status bar and home indicator, where a plain `clipped()`
/// would cut them at the safe area; the Mac window has no such margins, so
/// there it is the same as `clipped()`. A column at the window's edge also
/// runs on through that side's inset (the Duo's status bar column): the
/// bleeds say how far, by leading and trailing edge, and the shape turns
/// them into left and right, which it draws in.
private struct ColumnClip: Shape {
    var leadingBleed: CGFloat = 0
    var trailingBleed: CGFloat = 0
    var rightToLeft = false

    func path(in rect: CGRect) -> Path {
        let left = rightToLeft ? trailingBleed : leadingBleed
        let right = rightToLeft ? leadingBleed : trailingBleed
        return Path(CGRect(x: rect.minX - left, y: rect.minY - 1000,
                           width: rect.width + left + right, height: rect.height + 2000))
    }
}

/// How far from a column's leading edge a foldable's hinge runs down it, or
/// nil when none does: everywhere but an iPhone Duo opened like a book.
private struct PageHingeKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var pageHinge: CGFloat? {
        get { self[PageHingeKey.self] }
        set { self[PageHingeKey.self] = newValue }
    }
}
