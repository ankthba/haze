//
//  HazeMacApp.swift
//  HazeMac
//
//  Haze for the Mac. The same forecast, models, cards, sky, and glass as the
//  iPhone app, arranged for one window: a locations column, the page, and a
//  panel beside it for Settings and the radar. No system chrome: the sky runs
//  edge to edge and the controls are the app's own. And, because it is a Mac,
//  the temperature sits in the menu bar.
//

import SwiftUI
import AppKit

@main
struct HazeMacApp: App {
    @State private var viewModel = WeatherViewModel()
    @State private var windows = MacWindows()
    @AppStorage(Platform.menuBarKey) private var showsMenuBar = true

    init() {
        AppSetup.prepare()
        // Always a page at launch. Restoration can bring the app back with no
        // window at all (it was closed when the app last quit from the menu
        // bar), and a weather app that opens to nothing but a menu bar item
        // reads as broken. Re-opening the running app, exactly what a click
        // on its Dock icon does, opens the group's window.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            let hasPage = NSApp.windows.contains { $0.canBecomeMain && $0.contentView != nil }
            guard !hasPage else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = false
            _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL,
                                                              configuration: configuration)
        }
        #if DEBUG
        MacSnapshot.armIfRequested()
        #endif
    }

    var body: some Scene {
        // A group, so the window opens at launch and comes back from the
        // Dock, but only ever one of them: the app's state is one page. New
        // Window is gone from the File menu (see MacCommands), and "Open Haze" in the menu bar
        // brings the open window forward instead of making another.
        WindowGroup(id: MacWindows.mainWindowID) {
            MacRootView(viewModel: viewModel, windows: windows)
                .frame(minWidth: 900, minHeight: 620)
        }
        .defaultSize(width: 1240, height: 800)
        .windowStyle(.hiddenTitleBar)
        .commands {
            MacCommands(viewModel: viewModel, windows: windows)
        }

        MenuBarExtra(isInserted: $showsMenuBar) {
            MenuBarPanel(viewModel: viewModel)
        } label: {
            MenuBarLabel(viewModel: viewModel)
        }
        .menuBarExtraStyle(.window)
    }
}
