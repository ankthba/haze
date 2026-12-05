//
//  ControlRail.swift
//  Weather
//
//  The iPhone Duo keeps a column down one side of both its screens for the
//  status bar, and stands toolbars on end in it, under the status bar. There
//  every control moves into that column: the page's buttons, whatever the
//  open sheet, panel or card needs (close, expand, reset the map), and the
//  sun bar, stood on end at the column's foot. The page itself stops at the
//  column, so no line of content ever runs under a control. Everywhere else
//  (and on any SDK before iOS 27.1, which can't ask) nothing changes.
//
//  A screen publishes its controls with `railItems`; whoever stands the rail
//  (the page's root, a sheet's root) collects them with `controlRailHost`.
//

import SwiftUI

private struct ControlRailEdgeKey: EnvironmentKey {
    static let defaultValue: HorizontalEdge? = nil
}

extension EnvironmentValues {
    /// The side whose column the controls stand in, or nil to keep them
    /// where they always are. Only the iPhone Duo has one.
    var controlRailEdge: HorizontalEdge? {
        get { self[ControlRailEdgeKey.self] }
        set { self[ControlRailEdgeKey.self] = newValue }
    }
}

extension HorizontalEdge {
    /// The same side, as an edge of a rectangle.
    var edge: Edge { self == .leading ? .leading : .trailing }
    var edgeSet: Edge.Set { self == .leading ? .leading : .trailing }
}

extension View {
    /// Hands the system's vertical-toolbar edge down as `controlRailEdge`.
    func readsControlRailEdge() -> some View {
        modifier(ControlRailEdgeReader())
    }
}

private struct ControlRailEdgeReader: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS) && canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            content.modifier(SystemToolbarEdge())
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS) && canImport(SwiftUI, _version: 8.0.85)
@available(iOS 27.1, *)
private struct SystemToolbarEdge: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var edge

    func body(content: Content) -> some View {
        content.environment(\.controlRailEdge, edge)
    }
}
#endif

// MARK: - Items

/// One control a screen hands to the rail. Two items are the same when they
/// look the same; the action rides along with whichever was published last.
struct RailItem: Identifiable, Equatable {
    let id: String
    let symbol: String
    let label: String
    var isOn = false
    var isEnabled = true
    let action: () -> Void

    static func == (lhs: RailItem, rhs: RailItem) -> Bool {
        lhs.id == rhs.id && lhs.symbol == rhs.symbol && lhs.label == rhs.label
            && lhs.isOn == rhs.isOn && lhs.isEnabled == rhs.isEnabled
    }

    static func close(_ label: String = "Close", action: @escaping () -> Void) -> RailItem {
        RailItem(id: "close", symbol: "xmark", label: label, action: action)
    }

    static func expand(isExpanded: Bool, action: @escaping () -> Void) -> RailItem {
        RailItem(id: "expand",
                 symbol: isExpanded ? "arrow.down.right.and.arrow.up.left"
                                    : "arrow.up.left.and.arrow.down.right",
                 label: isExpanded ? "Back to a column" : "Fill the page",
                 action: action)
    }
}

struct RailItemsKey: PreferenceKey {
    static let defaultValue: [RailItem] = []
    static func reduce(value: inout [RailItem], nextValue: () -> [RailItem]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// The controls this screen would otherwise draw itself, for the rail.
    func railItems(_ items: [RailItem]) -> some View {
        preference(key: RailItemsKey.self, value: items)
    }

    /// Stands the rail over this view, with `lead` under the status bar
    /// (given whatever the screens below published), and `foot` at the
    /// bottom. Without a rail, nothing at all.
    func controlRailHost<Lead: View, Foot: View>(
        @ViewBuilder lead: @escaping ([RailItem]) -> Lead,
        @ViewBuilder foot: @escaping () -> Foot
    ) -> some View {
        modifier(ControlRailHost(lead: lead, foot: foot))
    }

    /// The root of a sheet or cover: the rail holds only what it publishes.
    func railSheetRoot() -> some View {
        controlRailHost { items in
            RailButtons(items: items)
        } foot: {
            EmptyView()
        }
    }
}

private struct ControlRailHost<Lead: View, Foot: View>: ViewModifier {
    let lead: ([RailItem]) -> Lead
    let foot: () -> Foot
    @Environment(\.controlRailEdge) private var railEdge
    @State private var items: [RailItem] = []
    /// Deeper glass while the screen below runs a bright map under the rail.
    @State private var shade: Double = 0

    func body(content: Content) -> some View {
        if let railEdge {
            content
                .onPreferenceChange(RailItemsKey.self) { items = $0 }
                .onPreferenceChange(GlassShadePreference.self) { shade = $0 }
                .overlay {
                    ControlRail(edge: railEdge) {
                        lead(items)
                    } foot: {
                        foot()
                    }
                    .environment(\.glassShade, shade)
                    .environment(\.catchesRain, true)
                }
        } else {
            content
        }
    }
}

// MARK: - The rail

/// The controls, stacked down the middle of the side column: the buttons
/// from just under the status bar at its top, the foot at its bottom. Lay it
/// over the whole window; it takes touches only on what it draws.
struct ControlRail<Content: View, Foot: View>: View {
    let edge: HorizontalEdge
    @ViewBuilder var content: Content
    @ViewBuilder var foot: Foot

    var body: some View {
        GeometryReader { geo in
            let column = edge == .trailing ? geo.safeAreaInsets.trailing : geo.safeAreaInsets.leading
            LiquidGlassGroup {
                VStack(spacing: 12) {
                    content
                    Spacer(minLength: 12)
                    foot
                }
            }
            // On the status bar's own centre line, which sits in from the
            // column's middle: it centres on the column less the margin the
            // screen's edge keeps.
            .frame(width: max(0, column - Self.screenEdgeMargin))
            .frame(width: column, alignment: edge == .trailing ? .leading : .trailing)
            .padding(.top, Self.statusBarHeight(geo, edge: edge) + 14)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: edge == .trailing ? .topTrailing : .topLeading)
            // Out of the page and into the column.
            .padding(edge.edgeSet, -column)
            .animation(UIPrefs.shared.reduceMotion ? nil
                       : .spring(response: 0.32, dampingFraction: 0.86),
                       value: column)
        }
        // A rail never grows past the column: the system's largest text
        // sizes would push its labels out of it.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// How far in from the screen's edge the status bar's column really
    /// starts, measured on both of the Duo's screens: its time and battery
    /// centre 7pt in from the middle of the reported column.
    private static var screenEdgeMargin: CGFloat { 14 }

    /// The status bar sits at the column's top as a reserved corner.
    private static func statusBarHeight(_ geo: GeometryProxy, edge: HorizontalEdge) -> CGFloat {
        if #available(iOS 26.0, macOS 26.0, *) {
            let corners = geo.containerCornerInsets
            return (edge == .trailing ? corners.topTrailing : corners.topLeading).height
        }
        return 0
    }
}

/// What the screens below published, in order, one button each.
struct RailButtons: View {
    let items: [RailItem]

    var body: some View {
        ForEach(items) { item in
            RailButton(item: item)
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
        }
    }
}

/// A short rule between the page's own controls and those of what's open.
struct RailDivider: View {
    var body: some View {
        Rectangle()
            .fill(.white.opacity(0.22))
            .frame(width: 22, height: 0.6)
            .padding(.vertical, 2)
    }
}

/// One of the page's floating controls: the glass circle the top row uses.
/// When it's on (its panel is open), it says so with a lit ring.
struct RailButton: View {
    let symbol: String
    let label: String
    var isOn = false
    let action: () -> Void

    init(symbol: String, label: String, isOn: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.isOn = isOn
        self.action = action
    }

    init(item: RailItem) {
        self.init(symbol: item.symbol, label: item.label, isOn: item.isOn, action: item.action)
        self.isEnabled = item.isEnabled
    }

    private var isEnabled = true

    static let diameter: CGFloat = 42

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: Self.diameter, height: Self.diameter)
        }
        .buttonStyle(CardButtonStyle())
        .overlay {
            Circle()
                .strokeBorder(.white.opacity(isOn ? 0.75 : 0), lineWidth: 1.2)
                .allowsHitTesting(false)
        }
        .foregroundStyle(.white)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - The sun, stood on end

/// The bottom bar's next sunset and sunrise, stood on end for the column in
/// the buttons' own glass and width: each a door to its side of the sun
/// page, with its verdict and its time. The sun's glyph already says which
/// half of the day, so the time drops its AM or PM.
struct RailSunPill: View {
    let bundle: WeatherBundle
    let onSunTap: (SunEvent.Kind) -> Void

    static let width: CGFloat = RailButton.diameter
    private static let shape = Capsule(style: .continuous)

    var body: some View {
        let events = BottomStatusBar.nextSunEvents(in: bundle)
        if !events.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(events.enumerated()), id: \.offset) { index, event in
                    if index > 0 {
                        Rectangle()
                            .fill(.white.opacity(0.2))
                            .frame(width: 18, height: 0.6)
                    }
                    eventButton(event)
                }
            }
            .frame(width: Self.width)
            .hazeGlass(Self.shape)
            .unlessLiquidGlass { $0.clipShape(Self.shape).shadow(color: .black.opacity(0.08), radius: 12, y: 2) }
        }
    }

    /// The quiet tiers' slate and silver vanish at this size on glass over a
    /// bright sky; they read in white, and only a sky worth looking up for
    /// earns its warm colour.
    private static func scoreInk(_ tier: SunQuality.Tier) -> Color {
        switch tier {
        case .poor, .fair: .white.opacity(0.92)
        default: tier.accent
        }
    }

    private func eventButton(_ event: BottomStatusBar.UpcomingSun) -> some View {
        Button {
            Haptics.tap()
            onSunTap(event.kind)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: event.kind.symbolName)
                    .symbolRenderingMode(.multicolor)
                    .font(.system(size: 15))
                if let rating = event.rating {
                    Text("\(rating.score)")
                        .font(.serif(.subheadline, weight: .semibold))
                        .foregroundStyle(Self.scoreInk(rating.tier))
                }
                Text(Fmt.clockTime(event.date, timezone: bundle.timezone))
                    .font(.serif(.caption2))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.top, 13)
            .padding(.bottom, 11)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(BottomStatusBar.accessibilityLabel(for: event, in: bundle))
        .accessibilityHint("Shows sunrise and sunset quality ratings")
        .accessibilityAddTraits(.isButton)
    }
}
