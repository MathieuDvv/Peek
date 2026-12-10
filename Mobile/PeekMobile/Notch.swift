import SwiftUI

/// A black shape glued to the bottom edge, its top corners rounded and its feet flaring into the edge, like
/// the camera notch turned upside down. Every corner is a smooth cubic (no hard quadratic kinks), and the
/// flares are wider than they are tall, so the edge seems to lift into the notch rather than meet it.
nonisolated struct NotchShape: Shape {
    var corner: CGFloat
    /// How far each flare reaches out along the edge, and how high it climbs the side.
    var flareWidth: CGFloat
    var flareHeight: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(corner, AnimatablePair(flareWidth, flareHeight)) }
        set { corner = newValue.first; flareWidth = newValue.second.first; flareHeight = newValue.second.second }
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
    /// The controls fade in once the shape has arrived (from the command bar, or at launch).
    @State private var contentShown = false

    private static let rowHeight: CGFloat = 34
    private static let urlHeight: CGFloat = 42
    private static let pillHeight: CGFloat = 18
    /// The feet: open, a deep sweep into the edge; shrunk to the pill, the small ones it always had.
    private var flare: CGFloat { collapsed ? 22 : 32 }
    private var flareHeight: CGFloat { collapsed ? 10 : 24 }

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
        return max(0, min(showsURL ? 316 : 290, screen - 2 * (sideInset + flare)))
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
                        .transition(.blurRise)
                }
                if collapsed { pill.transition(.blurFade) } else { line.transition(.blurFade) }
            }
            .opacity(contentShown ? 1 : 0)
            .blur(radius: contentShown ? 0 : 6)
            // Touches and swipes only over the controls, never in the home indicator strip below them.
            .contentShape(Rectangle())
            .gesture(drag)
            .padding(.horizontal, flare)
            .frame(width: width + flare * 2, height: height, alignment: .top)
            .background {
                NotchShape(corner: collapsed ? 12 : 17, flareWidth: flare, flareHeight: flareHeight)
                    .fill(.black)
                    .overlay(alignment: .top) { progressLine }
                    .matchedGeometryEffect(id: "promptBackground", in: space)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: height)
        .animation(Motion.notch, value: collapsed)
        .animation(Motion.notch, value: showOptions)
        .animation(Motion.snappy, value: tab.isSecure)
        .onChange(of: tab.barCollapsed) { _, now in if now { showOptions = false } }
        .onAppear {
            withAnimation(Motion.fade.delay(0.14)) { contentShown = true }
        }
        .sensoryFeedback(.selection, trigger: showOptions)
    }

    // MARK: States

    /// How far the page has loaded: a hairline of light along the notch's top edge.
    private var progressLine: some View {
        let loading = tab.isLoading && tab.url != nil && !collapsed
        return GeometryReader { g in
            let inset = flare + 16
            let track = max(0, g.size.width - inset * 2)
            Capsule()
                .fill(LinearGradient(colors: [.white.opacity(0.35), .white], startPoint: .leading, endPoint: .trailing))
                .frame(width: track * max(0.06, tab.progress), height: 2)
                .offset(x: inset, y: 1)
                .opacity(loading ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: tab.progress)
                .animation(.easeOut(duration: loading ? 0.1 : 0.45), value: loading)
        }
        .frame(height: 3)
        .allowsHitTesting(false)
    }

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
                PeekIcon(.incognito, size: 15).foregroundStyle(Look.secondary)
            } else if browser.isOnMac(tab) {
                LiveDot()
            }
            if showsURL, !tab.isSecure {
                Image(systemName: "lock.slash")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.4))
                    .transition(.blurFade)
                    .accessibilityLabel("Not secure")
            }
            address
                .lineLimit(1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .modifier(NotchAddressGesture(edit: editAddress, ask: askAction))
            MetalButton(size: showsURL ? 29 : 25, action: openTabs) {
                Text("\(browser.tabs.count)").font(.system(size: showsURL ? 12 : 11, weight: .semibold, design: .monospaced))
            }
            .matchedTransitionSource(id: "tabs", in: space)
            .accessibilityLabel("Tabs")
        }
        .padding(.leading, 14)
        .padding(.trailing, showsURL ? 7 : 5)
        .frame(height: showsURL ? Self.urlHeight : Self.rowHeight)
    }

    private var address: Text {
        guard let url = tab.url else {
            return Text("Search or enter address").font(.system(size: 13.5)).foregroundStyle(Look.tertiary)
        }
        let host = Text(url.displayHost + "/").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(.white)
        let title = Text(" " + tab.title).font(.system(size: 13.5)).foregroundStyle(Look.secondary)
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
                    let delta = dx < -50 ? 1 : dx > 50 ? -1 : 0
                    if delta != 0, browser.hasAdjacent(delta) { slide(to: delta); return }
                } else if dy < -24 {
                    if collapsed { tab.barCollapsed = false } else { showOptions = true }
                } else if dy > 24 {
                    if showOptions { showOptions = false } else if tab.url != nil { tab.barCollapsed = true }
                }
                withAnimation(Motion.snappy) { swipe = 0 }
            }
    }

    /// The page slides off the way you swiped and the next one comes in from the other side.
    private func slide(to delta: Int) {
        let distance: CGFloat = 140
        withAnimation(.easeIn(duration: 0.11)) { swipe = delta > 0 ? -distance : distance }
        Task {
            try? await Task.sleep(for: .milliseconds(110))
            browser.selectAdjacent(delta)
            var jump = Transaction()
            jump.disablesAnimations = true
            withTransaction(jump) { swipe = delta > 0 ? distance : -distance }
            try? await Task.sleep(for: .milliseconds(16))
            withAnimation(Motion.snappy) { swipe = 0 }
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
