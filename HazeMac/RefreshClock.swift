//
//  RefreshClock.swift
//  HazeMac
//
//  The Mac keeps running with its window closed (the temperature stays in
//  the menu bar), so the page's refresh and the rain and advisory check
//  can't live in the window: they'd stop the moment it closed, and the menu
//  bar would show the morning's reading all evening. This clock lives as
//  long as the app, starts once whoever asks first (the window or the menu
//  bar), and reads the refresh interval afresh each time round.
//

#if os(macOS)
import Foundation

@MainActor
enum RefreshClock {
    private static var task: Task<Void, Never>?

    static func start(_ viewModel: WeatherViewModel) {
        guard task == nil else { return }
        task = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Double(viewModel.refreshMinutes) * 60))
                guard !Task.isCancelled, viewModel.bundle != nil else { continue }
                await viewModel.refresh()
                await RainAlertsService.runCheck()
            }
        }
    }
}
#endif
