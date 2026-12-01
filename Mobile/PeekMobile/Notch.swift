import SwiftUI

/// A black shape glued to the bottom edge, its top corners rounded and its feet flaring into the edge, like
/// the camera notch turned upside down. Every corner is a smooth cubic (no hard quadratic kinks), and the
/// flares are wider than they are tall, so the edge seems to lift into the notch rather than meet it.
nonisolated struct NotchShape: Shape {
    var corner: CGFloat
    /// How far each flare reaches out along the edge, and how high it climbs the side.
    var flareWidth: CGFloat
    var flareHeight: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(corner, flareHeight) }
        set { corner = newValue.first; flareHeight = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let fw = min(flareWidth, w / 4), fh = min(flareHeight, h / 2)
        let r = max(0, min(corner, (w - 2 * fw) / 2, h - fh))
        // Control-point ratios that give a continuous, squircle-like turn rather than a circular one.
        let k: CGFloat = 0.55, soft: CGFloat = 0.62
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h))
        // Left flare: leaves the edge almost flat, then rises into the side.
        p.addCurve(to: CGPoint(x: fw, y: h - fh),
                   control1: CGPoint(x: fw * soft, y: h), control2: CGPoint(x: fw, y: h - fh * (1 - soft)))
        p.addLine(to: CGPoint(x: fw, y: r))
        p.addCurve(to: CGPoint(x: fw + r, y: 0),
                   control1: CGPoint(x: fw, y: r * (1 - k)), control2: CGPoint(x: fw + r * (1 - k), y: 0))
        p.addLine(to: CGPoint(x: w - fw - r, y: 0))
        p.addCurve(to: CGPoint(x: w - fw, y: r),
                   control1: CGPoint(x: w - fw - r * (1 - k), y: 0), control2: CGPoint(x: w - fw, y: r * (1 - k)))
        p.addLine(to: CGPoint(x: w - fw, y: h - fh))
        p.addCurve(to: CGPoint(x: w, y: h),
                   control1: CGPoint(x: w - fw, y: h - fh * (1 - soft)), control2: CGPoint(x: w - fw * soft, y: h))
        p.closeSubpath()
        return p
    }
}

/// All the browser's chrome, in one black notch at the bottom of the screen.
/// Tap: edit the address. Hold: Ask. Swipe sideways: change tabs. Swipe up: options. Swipe down: put them away, then shrink.
/// While you read down a page it narrows to a pill that just says where you are.
struct Notch: View {
    @Environment(Browser.self) private var browser
    let space: Namespace.ID
    /// The home indicator's strip at the foot of the screen (0 on phones with a home button).
    let bottomInset: CGFloat
    @Binding var swipe: CGFloat
    let editAddress: () -> Void
    let openAsk: () -> Void
    @AppStorage(Settings.Key.aiEnabled) private var aiEnabled = true
    @AppStorage(Settings.Key.askModel) private var askModel = "auto"
    let openTabs: () -> Void

    @State private var showOptions = false

    private static let rowHeight: CGFloat = 34
    private static let urlHeight: CGFloat = 48
    private static let pillHeight: CGFloat = 18
    private static let flare: CGFloat = 22
    private static let flareHeight: CGFloat = 16

    /// The home gesture still owns the bottom edge. Keep the main tap targets above the indicator.
    static func clearance(_ bottomInset: CGFloat) -> CGFloat {
        bottomInset > 0 ? min(18, max(10, bottomInset - 14)) : 3
    }

    /// The display's own corner radius (UIKit keeps it private; 0 on phones with square corners).
    private static let displayCorner: CGFloat = {
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        return (screen?.value(forKey: "_displayCornerRadius") as? CGFloat) ?? 0
    }()

    /// How much of the screen's foot each state takes, home indicator strip included.
    static func height(collapsed: Bool, showsURL: Bool, bottomInset: CGFloat) -> CGFloat {
        if collapsed { return pillHeight + (bottomInset > 0 ? 10 : 4) }
        return (showsURL ? urlHeight : rowHeight) + clearance(bottomInset)
    }

    /// The flat part of the bottom edge. Display corners are continuous curves that start well before their
    /// radius, so the notch's feet stand clear of them and it grows out of the edge, never off a curve.
    private func maxWidth(_ screen: CGFloat) -> CGFloat {
        let corner = Self.displayCorner > 0 ? Self.displayCorner : (bottomInset > 0 ? screen * 0.14 : 0)
        let sideInset = showsURL && !collapsed ? max(8, corner * 0.6) : corner * 1.15
        return max(0, min(showsURL ? 360 : 320, screen - 2 * (sideInset + Self.flare)))
    }
    private static let optionsHeight: CGFloat = 48

    private var tab: PageTab { browser.active }
    private var showsURL: Bool { tab.url != nil }
    private var collapsed: Bool { tab.barCollapsed && showsURL && !showOptions }
    private var height: CGFloat {
        Self.height(collapsed: collapsed, showsURL: showsURL, bottomInset: bottomInset)
            + (showOptions ? Self.optionsHeight : 0)
    }

    var body: some View {
        GeometryReader { g in
            let full = maxWidth(g.size.width)
            let width = collapsed ? min(150, full) : full
            VStack(spacing: 0) {
                if showOptions {
                    options
                        .frame(height: Self.optionsHeight)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if collapsed { pill } else { line }
            }
            // Touches and swipes only over the controls, never in the home indicator strip below them.
            .contentShape(Rectangle())
            .gesture(drag)
            .padding(.horizontal, Self.flare)
            .frame(width: width + Self.flare * 2, height: height, alignment: .top)
            .background {
                NotchShape(corner: collapsed ? 12 : 18, flareWidth: Self.flare,
                           flareHeight: collapsed ? 10 : Self.flareHeight)
                    .fill(.black)
                    .matchedGeometryEffect(id: "promptBackground", in: space)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: height)
        .animation(.spring(duration: 0.4, bounce: 0.18), value: collapsed)
        .animation(.spring(duration: 0.4, bounce: 0.18), value: showOptions)
        .onChange(of: tab.barCollapsed) { _, now in if now { showOptions = false } }
        .sensoryFeedback(.selection, trigger: showOptions)
    }

    // MARK: States

    /// Collapsed: where you are, and nothing else.
    private var pill: some View {
        HStack(spacing: 5) {
            if browser.isOnMac(tab) { LiveDot() }
            Text(tab.url?.displayHost ?? "").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: Self.pillHeight)
        .padding(.top, bottomInset > 0 ? 3 : 1)
        .modifier(NotchAddressGesture(edit: editAddress, ask: askAction))
    }

    private var askAction: (() -> Void)? {
        Settings.canAsk(isPrivate: tab.isPrivate, aiEnabled: aiEnabled, askModel: askModel) ? openAsk : nil
    }

    /// Open: the address, and the tab count on its metal button.
    private var line: some View {
        HStack(spacing: 7) {
            if tab.isPrivate {
                PeekIcon(.incognito, size: 16).foregroundStyle(Look.secondary)
            } else if browser.isOnMac(tab) {
                LiveDot()
            }
            address
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .modifier(NotchAddressGesture(edit: editAddress, ask: askAction))
            MetalButton(size: showsURL ? 34 : 26, action: openTabs) {
                Text("\(browser.tabs.count)").font(.system(size: showsURL ? 13 : 11, weight: .semibold, design: .monospaced))
            }
            .matchedTransitionSource(id: "tabs", in: space)
            .accessibilityLabel("Tabs")
        }
        .padding(.leading, 16)
        .padding(.trailing, showsURL ? 8 : 5)
        .frame(height: showsURL ? Self.urlHeight : Self.rowHeight)
    }

    private var address: Text {
        guard let url = tab.url else {
            return Text("Search or enter address").font(.system(size: 14)).foregroundStyle(Look.tertiary)
        }
        let host = Text(url.displayHost + "/").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
        let title = Text(" " + tab.title).font(.system(size: 15)).foregroundStyle(Look.secondary)
        return Text("\(host)\(title)")
    }

    /// Swiped up: what you can do with this page, and with your Mac.
    private var options: some View {
        HStack(spacing: 0) {
            option(.back, "Back", enabled: tab.canGoBack) { tab.webView.goBack() }
            option(.forward, "Forward", enabled: tab.webView.canGoForward) { tab.webView.goForward() }
            option(.reload, "Reload", enabled: tab.url != nil) { tab.webView.reload() }
            if let url = tab.url {
                ShareLink(item: url) { optionLabel(.link, "Share") }
                    .frame(maxWidth: .infinity)
            } else {
                option(.link, "Share", enabled: false) {}
            }
            if !tab.isPrivate, browser.sync.front != nil, browser.mode != .following {
                option(.phone, "Follow", live: true) { browser.follow() }
            } else {
                option(.tab, "To Mac", enabled: tab.url != nil && browser.sync.connected && !tab.isPrivate) {
                    browser.sendToMac(tab)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
    }

    private func option(_ icon: HugeIcon, _ label: String, enabled: Bool = true, live: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button {
            action()
            showOptions = false
        } label: {
            optionLabel(icon, label, live: live)
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .frame(maxWidth: .infinity)
    }

    private func optionLabel(_ icon: HugeIcon, _ label: String, live: Bool = false) -> some View {
        PeekIcon(icon, size: 21)
            .foregroundStyle(live ? Look.live : .white)
            .frame(width: 48, height: 36)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .accessibilityLabel(label)
    }

    // MARK: Gestures

    private var drag: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if abs(value.translation.width) > abs(value.translation.height) {
                    swipe = value.translation.width * 0.4
                }
            }
            .onEnded { value in
                let dx = value.translation.width, dy = value.translation.height
                if abs(dx) > abs(dy) {
                    if dx < -50 { browser.selectAdjacent(1) } else if dx > 50 { browser.selectAdjacent(-1) }
                } else if dy < -24 {
                    if collapsed { tab.barCollapsed = false } else { showOptions = true }
                } else if dy > 24 {
                    if showOptions { showOptions = false } else if tab.url != nil { tab.barCollapsed = true }
                }
                withAnimation(.spring(duration: 0.35, bounce: 0.2)) { swipe = 0 }
            }
    }
}


private struct NotchAddressGesture: ViewModifier {
    let edit: () -> Void
    let ask: (() -> Void)?

    func body(content: Content) -> some View {
        if let ask {
            content
                .contentShape(Rectangle())
                .gesture(LongPressGesture(minimumDuration: 0.45, maximumDistance: 10)
                    .exclusively(before: TapGesture())
                    .onEnded { value in
                        switch value {
                        case .first: ask()
                        case .second: edit()
                        }
                    })
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { edit() }
                .accessibilityAction(named: Text("Ask")) { ask() }
        } else {
            content
                .contentShape(Rectangle())
                .onTapGesture(perform: edit)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { edit() }
        }
    }
}
