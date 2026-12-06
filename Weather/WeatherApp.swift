//
//  WeatherApp.swift
//  Weather
//
//  Created by Aniketh Bandlamudi on 6/4/26.
//

import SwiftUI

@main
struct WeatherApp: App {
    @State private var viewModel = WeatherViewModel()
    @State private var windows = MacWindows()

    init() {
        AppSetup.prepare()
        // Background-task handlers must be registered before launch finishes.
        RainAlertsService.register()
        // The watch reads what the widgets read, sent across as it changes.
        WatchBridge.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG && os(iOS)
            if let icon = IconStage.name {
                IconStage(name: icon)
            } else {
                AppRoot(viewModel: viewModel, windows: windows)
            }
            #else
            AppRoot(viewModel: viewModel, windows: windows)
            #endif
        }
        // The iPad's menu bar and keyboard shortcuts: the Mac's own commands,
        // since the full-width iPad is the Mac's window.
        .commands {
            MacCommands(viewModel: viewModel, windows: windows)
        }
    }
}

/// The iPhone's page, or wherever there's room for it, the Mac's window: the
/// locations column, the spread, and a panel for Settings and the radar.
/// Room is the size class, never the device: an iPad at full width and an
/// iPhone Duo opened flat are both regular both ways. A narrow iPad window
/// (Slide Over, a third of a split), the Duo closed or sharing its inner
/// screen, and a Pro Max on its side (regular wide but compact tall) are all
/// phone-shaped, so they get the phone's page. Both layouts share one view
/// model and one set of window state, so crossing the line never refetches,
/// loses the place, or closes what was open.
private struct AppRoot: View {
    @Bindable var viewModel: WeatherViewModel
    @Bindable var windows: MacWindows

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var usesWideLayout: Bool {
        horizontalSizeClass == .regular && verticalSizeClass == .regular
    }

    var body: some View {
        Group {
            if usesWideLayout {
                MacRootView(viewModel: viewModel, windows: windows)
            } else {
                ContentView(viewModel: viewModel, windows: windows)
            }
        }
        .modifier(RailSidebarDefault(windows: windows))
        #if DEBUG
        // Demo reel (`-hazeTour`): fetch every saved place once so each is
        // cached, pause, then walk through them in order for a recording.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-hazeTour") else { return }
            try? await Task.sleep(for: .seconds(3))
            let places = viewModel.savedPlaces
            for place in places.reversed() {
                await viewModel.select(place)
                try? await Task.sleep(for: .seconds(1.2))
            }
            try? await Task.sleep(for: .seconds(8))
            for place in places.dropFirst() {
                await viewModel.select(place)
                try? await Task.sleep(for: .seconds(3.9))
            }
        }
        #endif
        .onChange(of: usesWideLayout, initial: true) { _, wide in windows.isWide = wide }
        .readsControlRailEdge()
        // Every page is white type on a sky, and every sheet already draws
        // dark; this brings the status bar along, which otherwise follows the
        // system and turns black over the sky in light mode.
        .preferredColorScheme(.dark)
    }
}

/// The iPhone Duo opens onto the page, not the locations list: the first
/// time a rail is seen the wide layout's column starts folded away.
private struct RailSidebarDefault: ViewModifier {
    let windows: MacWindows
    @Environment(\.controlRailEdge) private var railEdge

    func body(content: Content) -> some View {
        content.onChange(of: railEdge, initial: true) { _, edge in
            guard edge != nil, !windows.hasFoldedSidebarForRail else { return }
            windows.hasFoldedSidebarForRail = true
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) { windows.sidebarVisible = false }
        }
    }
}
