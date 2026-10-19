//
//  MacWindows.swift
//  HazeMac
//
//  The bits of window state that menu commands and the floating buttons share:
//  which column is showing, which panel is open and how wide, which sheet is
//  up, and a nudge that moves focus into the search field. The full-width
//  iPad runs the same layout, so it keeps the same state.
//

import Foundation
import CoreGraphics
import Observation

@MainActor
@Observable
final class MacWindows {
    static let mainWindowID = "main"

    /// What the right-hand panel holds. Settings and the radar live in the
    /// window, beside the page, rather than in windows of their own.
    enum Panel: Equatable {
        case settings
        case radar
        /// The sunrise and sunset page: a panel only on the opened iPhone
        /// Duo, where it takes the far page beside the hero. Elsewhere it
        /// floats as a card.
        case sun
    }

    /// The locations column; ⌃⌘S or the list button folds it away.
    var sidebarVisible = true
    /// The iPhone Duo opens on the page with its locations folded away, once
    /// per launch; after that the column stays however it was left.
    var hasFoldedSidebarForRail = false
    /// How far the top row's first control steps in to clear the window's
    /// own buttons: the traffic lights on the Mac, and on the iPad the
    /// window controls when the app is in a resizable window (none when it
    /// fills the screen). The root measures it; the columns read it.
    #if os(macOS)
    var windowControlsWidth: CGFloat = 86
    #else
    var windowControlsWidth: CGFloat = 0
    #endif
    var panel: Panel?
    /// Whether the window is showing the wide layout (always, on the Mac;
    /// on the iPad only at full width), for the commands that need it.
    #if os(macOS)
    var isWide = true
    #else
    var isWide = false
    #endif
    /// The panel grown to the whole page, and back to a column.
    var panelExpanded = false

    var showSunEvents = false
    var sunEventsKind: SunEvent.Kind = .sunset
    var showAlerts = false
    /// Bumped by ⌘F and by "Choose a City" in the intro; the sidebar answers
    /// by putting the cursor in its search field.
    var searchFocusRequest = 0

    /// The buttons toggle: the same one again closes the panel.
    func toggle(_ which: Panel) {
        if panel == which {
            panel = nil
        } else {
            panel = which
        }
    }

    func closePanel() {
        panel = nil
    }

    /// Set while the opened Duo's wide layout is showing: there the sun page
    /// opens on the far page instead of as a card.
    var sunOpensAsPanel = false

    func openSun(_ kind: SunEvent.Kind) {
        sunEventsKind = kind
        if sunOpensAsPanel {
            panel = .sun
        } else {
            showSunEvents = true
        }
    }

    func requestSearchFocus() {
        // A folded-away column has no field to focus: bring it back first,
        // and let it take the focus as it arrives.
        if !sidebarVisible {
            sidebarVisible = true
            wantsSearchFocus = true
        }
        searchFocusRequest += 1
    }

    /// Set when a search was asked for while the column was folded away.
    var wantsSearchFocus = false
}

/// A row in the locations sidebar.
enum SidebarItem: Hashable {
    case currentLocation
    case place(String)
}
