//
//  PlatformCompat.swift
//  Weather
//
//  Small shims so the iOS-flavored UI also compiles cleanly on macOS/visionOS,
//  plus the handful of places where the Mac build wants a slightly different
//  answer (a title bar instead of a status bar, a pointer instead of a finger)
//  without every view growing its own #if.
//

import SwiftUI
import CoreLocation

enum Platform {
    #if os(macOS)
    static let isMac = true
    #else
    static let isMac = false
    #endif

    /// Whether this device has a Taptic Engine to drive: iPhones do, iPads
    /// don't, and on the Mac the trackpad stands in.
    static var hasHaptics: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        true
        #endif
    }

    /// Room to leave above a page's first line, clear of the floating close
    /// button (and, on the iPhone, the status bar).
    static var sheetTopInset: CGFloat { 44 }

    /// Whether the Mac app shows the temperature in the menu bar.
    static let menuBarKey = "mac_menu_bar_enabled"
}

extension View {
    /// Charts and anything else that buckets time by the environment's
    /// calendar, in the place's own zone: hour ticks fall on its hours, not
    /// the phone's (a +5:30 city viewed from New York would tick at :30).
    func inPlaceTime(_ timezone: TimeZone) -> some View {
        var calendar = Calendar.current
        calendar.timeZone = timezone
        return environment(\.calendar, calendar).environment(\.timeZone, timezone)
    }

    /// Inline navigation title on platforms that support it; no-op elsewhere.
    @ViewBuilder
    func inlineNavigationTitle() -> some View {
        #if os(iOS) || os(visionOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// Grouped list styling that degrades gracefully off iOS.
    @ViewBuilder
    func groupedListStyle() -> some View {
        #if os(iOS) || os(visionOS)
        self.listStyle(.insetGrouped)
        #else
        self.listStyle(.inset)
        #endif
    }

    /// A Mac sheet sizes itself to its content, and the app's scrolling pages
    /// have no intrinsic size to offer, so they are given a comfortable page.
    /// No-op on iOS, where a sheet is always the whole screen.
    @ViewBuilder
    func macSheetFrame(width: CGFloat = 580, height: CGFloat = 760) -> some View {
        #if os(macOS)
        self.frame(minWidth: 480, idealWidth: width, minHeight: 540, idealHeight: height)
        #else
        self
        #endif
    }

    /// Capitalises each word while typing a place name; iOS keyboards only.
    @ViewBuilder
    func wordsAutocapitalization() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.words)
        #else
        self
        #endif
    }

    /// The app's own switch on the Mac; the system's white-tinted one on the
    /// iPhone, where it already belongs.
    @ViewBuilder
    /// The app's own switch, on every platform. It used to be Mac-only, on
    /// the reasoning that the tinted system switch sat well enough on the
    /// sky; side by side with the Mac's glass it just read as a different
    /// app's control, so both wear the same one now.
    func hazeToggleStyle() -> some View {
        self.toggleStyle(HazeToggleStyle())
    }

    /// `containerRelativeFrame(.horizontal)` on the iPhone; on the Mac, and
    /// in the wide iPad's side panel, that measures the window, not the
    /// column, so a full-width frame stands in.
    @ViewBuilder
    func pinnedToContainerWidth(inPanel: Bool = false) -> some View {
        #if os(macOS)
        self.frame(maxWidth: .infinity)
        #else
        if inPanel {
            self.frame(maxWidth: .infinity)
        } else {
            self.containerRelativeFrame(.horizontal)
        }
        #endif
    }

    /// A quiet lift under the pointer, so a row that opens something says so
    /// before it's clicked. Nothing on touch platforms, where hover doesn't exist.
    func hoverHighlight(cornerRadius: CGFloat = 12, bleed: CGFloat = 10,
                        enabled: Bool = true) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius, bleed: bleed, enabled: enabled))
    }
}

private struct HoverHighlight: ViewModifier {
    let cornerRadius: CGFloat
    /// How far past the content's own edges the lift extends.
    let bleed: CGFloat
    let enabled: Bool
    @State private var hovering = false

    #if DEBUG
    /// A scripted snapshot shouldn't light whatever row the pointer happens
    /// to be resting over.
    private static let suppressed = ProcessInfo.processInfo.arguments.contains("-hazeSnapshot")
    #else
    private static let suppressed = false
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.white.opacity(hovering && enabled && !Self.suppressed ? 0.07 : 0))
                    .padding(.horizontal, -bleed)
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.15), value: hovering)
        #elseif os(iOS)
        // The iPad's pointer lifts a row the system's own way.
        content.hoverEffect(.highlight, isEnabled: enabled)
        #else
        content
        #endif
    }
}

extension CLAuthorizationStatus {
    /// Whether the app may ask for a fix. macOS has no "while using" tier;
    /// its single "authorized" state is spelled `authorizedAlways`.
    var isAuthorizedForApp: Bool {
        #if os(macOS)
        self == .authorizedAlways
        #else
        self == .authorizedWhenInUse || self == .authorizedAlways
        #endif
    }
}

// MARK: - Sheets

/// The Mac, and the iPad at full width, show the iPhone's sheets as cards in
/// the window, over a blur of the page, rather than as system sheets that dim
/// everything behind them. Whoever wants to show one hands it here; the window
/// root draws it. With no presenter in the environment (the iPhone layout),
/// `hazeSheet` falls back to a system sheet.
@MainActor
@Observable
final class CardPresenter {
    struct Card: Identifiable {
        let id = UUID()
        let content: AnyView
        /// Clears the presenting view's own state, which in turn clears the card.
        let onClose: () -> Void
    }

    private(set) var card: Card?

    /// Shows a card, and returns its id for the owner to clear it by. A card
    /// already up from another owner is replaced, and that owner is told, so
    /// its own state never claims a card that's gone (and its button works
    /// next time). `replacing` is the owner's own previous card, if any.
    @discardableResult
    func present<Content: View>(_ content: Content, replacing: UUID? = nil,
                                onClose: @escaping () -> Void) -> UUID {
        let previous = card
        let next = Card(content: AnyView(content), onClose: onClose)
        card = next
        if let previous, previous.id != replacing { previous.onClose() }
        return next.id
    }

    /// Called when the card's owner has let go of it; only its own card goes.
    func clear(_ id: UUID?) {
        if let id, card?.id == id { card = nil }
    }

    /// The backdrop was clicked, the card's close button or Escape pressed.
    /// The card goes at once, whether or not its owner is still on screen to
    /// hear about it (a rotation or a resize can take the owner away while
    /// its card is up, and a card nobody can clear would swallow every touch).
    func dismissCurrent() {
        guard let current = card else { return }
        card = nil
        current.onClose()
    }
}

private struct CardPresenterKey: EnvironmentKey {
    static let defaultValue: CardPresenter? = nil
}

extension EnvironmentValues {
    var cardPresenter: CardPresenter? {
        get { self[CardPresenterKey.self] }
        set { self[CardPresenterKey.self] = newValue }
    }
}

extension View {
    /// A sheet on the iPhone; a card over the blurred window on the Mac and
    /// the full-width iPad. The content gets a `close` to call from its own
    /// close button.
    func hazeSheet<Item: Identifiable, Page: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item, _ close: @escaping () -> Void) -> Page
    ) -> some View {
        modifier(HazeItemSheet(item: item, content: content))
    }

    func hazeSheet<Page: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping (_ close: @escaping () -> Void) -> Page
    ) -> some View {
        modifier(HazeBoolSheet(isPresented: isPresented, content: content))
    }

    /// Escape, from a hardware keyboard: the Mac's exit command, or the key
    /// itself on the iPad, where there is no exit command.
    @ViewBuilder
    func onEscape(perform action: @escaping () -> Void) -> some View {
        #if os(macOS)
        self.onExitCommand(perform: action)
        #else
        self.onKeyPress(.escape) {
            action()
            return .handled
        }
        #endif
    }
}

private struct HazeItemSheet<Item: Identifiable, Page: View>: ViewModifier {
    @Binding var item: Item?
    let content: (Item, _ close: @escaping () -> Void) -> Page
    @Environment(\.cardPresenter) private var presenter
    @State private var cardID: UUID?

    func body(content base: Content) -> some View {
        if let presenter {
            base.onChange(of: item?.id) {
                if let item {
                    cardID = presenter.present(content(item) { presenter.dismissCurrent() },
                                               replacing: cardID) { self.item = nil }
                } else {
                    presenter.clear(cardID)
                    cardID = nil
                }
            }
        } else {
            #if os(macOS)
            base
            #else
            base.sheet(item: $item) { item in
                content(item) { self.item = nil }
                    .railSheetRoot()
            }
            #endif
        }
    }
}

private struct HazeBoolSheet<Page: View>: ViewModifier {
    @Binding var isPresented: Bool
    let content: (_ close: @escaping () -> Void) -> Page
    @Environment(\.cardPresenter) private var presenter
    @State private var cardID: UUID?

    private func show(on presenter: CardPresenter) {
        cardID = presenter.present(content { presenter.dismissCurrent() },
                                   replacing: cardID) { isPresented = false }
    }

    func body(content base: Content) -> some View {
        if let presenter {
            base
                // Already open as the wide layout appears: the phone page had
                // it up as a sheet when the window grew (a foldable opened).
                .onAppear {
                    if isPresented { show(on: presenter) }
                }
                .onChange(of: isPresented) {
                    if isPresented {
                        show(on: presenter)
                    } else {
                        presenter.clear(cardID)
                        cardID = nil
                    }
                }
        } else {
            #if os(macOS)
            base
            #else
            base.sheet(isPresented: $isPresented) {
                content { isPresented = false }
                    .railSheetRoot()
            }
            #endif
        }
    }
}
