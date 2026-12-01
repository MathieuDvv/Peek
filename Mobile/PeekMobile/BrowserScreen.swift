import SafariServices
import SwiftUI
import WebKit

@main
struct PeekMobileApp: App {
    @State private var browser = Browser()
    var body: some Scene {
        WindowGroup {
            BrowserScreen()
                .environment(browser)
                .onOpenURL { url in
                    guard url.host != nil, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
                    if browser.isPrivate { browser.setPrivate(false) }
                    if browser.active.url == nil { browser.active.load(url) }
                    else { browser.newTab(url) }
                }
        }
    }
}

/// The page takes the whole screen. The chrome is one strip in the site's own color at the bottom, where
/// your thumb is, that shrinks to a sliver while you read down the page.
struct BrowserScreen: View {
    @Environment(Browser.self) private var browser
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showTabs = false
    @State private var showCommand = false
    @State private var commandStartsInAsk = false
    @State private var addressToEdit: URL?
    @State private var swipe: CGFloat = 0

    private var tab: PageTab { browser.active }

    /// The bar's color: the site's, light gray when it gives none, black on a new tab.
    private var frame: UIColor {
        tab.url == nil ? .black : (tab.color ?? Look.noColorFrame)
    }

    var body: some View {
        GeometryReader { proxy in
            content(bottomInset: proxy.safeAreaInsets.bottom)
        }
    }

    private func content(bottomInset: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            page(bottomInset: bottomInset)
                // Top to bottom, under the status bar and the bar; clear of side insets (a camera column).
                .ignoresSafeArea(edges: [.top, .bottom])
                .offset(x: swipe)
                // The status bar sits on the site's color, like the bar below.
                .overlay(alignment: .top) {
                    if tab.url != nil { Color(frame).ignoresSafeArea(edges: .top).frame(height: 0) }
                }

            VStack(spacing: 8) {
                LinkBanner()
                // On a new tab, what the Mac is reading sits just above the bar, one tap from following it.
                if tab.url == nil, !browser.isPrivate, let front = browser.sync.front {
                    ContinueCard(tab: front)
                        .padding(.horizontal, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if !showCommand {
                    Notch(space: space, bottomInset: bottomInset, swipe: $swipe,
                          editAddress: { openCommand(editing: tab.url) }, openAsk: { openCommand(asking: true) },
                          openTabs: openTabs)
                        .transition(.opacity)
                }
            }
            // The bar sits down in the home indicator's strip instead of stacking on top of it.
            .ignoresSafeArea(edges: .bottom)
            .ignoresSafeArea(.keyboard)
            .opacity(showCommand || browser.ask != nil ? 0 : 1)
            .allowsHitTesting(!showCommand && browser.ask == nil)
            .accessibilityHidden(showCommand || browser.ask != nil)

            if showCommand {
                CommandOverlay(isPresented: $showCommand, ask: commandStartsInAsk, editing: addressToEdit,
                               chrome: space, openSafari: presentSafari)
                    .zIndex(1)
            }
        }
        .background(Color(frame).ignoresSafeArea())
        .animation(.easeOut(duration: 0.3), value: tab.color)
        .animation(.spring(duration: 0.35), value: browser.mode)
        .preferredColorScheme(frame.isDark ? .dark : .light)
        .sheet(isPresented: Binding(get: { browser.ask != nil }, set: { if !$0 { browser.ask = nil } })) {
            if let session = browser.ask { AnswerSheet(session: session) }
        }
        .sheet(item: Binding(get: { browser.extensions.popup }, set: { browser.extensions.popup = $0 })) { popup in
            ExtensionPopupView(controller: popup.controller)
        }
        .alert("Copy Mac Sign-in", isPresented: Binding(get: { browser.sync.siteTransferMessage != nil },
                                                           set: { if !$0 { browser.sync.siteTransferMessage = nil } })) {
            Button("OK") { browser.sync.siteTransferMessage = nil }
        } message: {
            Text(browser.sync.siteTransferMessage ?? "")
        }
        .fullScreenCover(isPresented: $showTabs) {
            TabsScreen(openCommand: { openCommand() })
                .navigationTransition(.zoom(sourceID: "tabs", in: space))
        }
    }

    @ViewBuilder private func page(bottomInset: CGFloat) -> some View {
        if tab.url == nil {
            NewTabView(openCommand: { openCommand() })
        } else {
            // The page scrolls right down to the bar: only the bar's own height is held back.
            WebViewHost(webView: tab.webView,
                        bottomInset: max(0, Notch.height(collapsed: tab.barCollapsed, showsURL: true, bottomInset: bottomInset) - bottomInset))
                .id(tab.id)
        }
    }

    private func openCommand(asking: Bool = false, editing: URL? = nil) {
        commandStartsInAsk = asking
        addressToEdit = editing
        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.12)) { showCommand = true }
    }

    private func presentSafari(_ url: URL) {
        guard !tab.isPrivate, let window = tab.webView.window, var presenter = window.rootViewController else { return }
        while let shown = presenter.presentedViewController { presenter = shown }
        let safari = SFSafariViewController(url: url)
        safari.dismissButtonStyle = .close
        presenter.present(safari, animated: true)
    }

    private func openTabs() {
        Task {
            await browser.active.takeSnapshot()
            showTabs = true
        }
    }
}

private struct ExtensionPopupView: UIViewControllerRepresentable {
    let controller: UIViewController
    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ controller: UIViewController, context: Context) {}
}

/// Hosts the front tab's web view; tabs keep their own, so switching never reloads a page.
struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    /// Extra room at the end of the page, on top of the safe area, so its last lines clear the bar.
    var bottomInset: CGFloat = 0
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {
        guard view.scrollView.contentInset.bottom != bottomInset else { return }
        view.scrollView.contentInset.bottom = bottomInset
        view.scrollView.verticalScrollIndicatorInsets.bottom = bottomInset
    }
}

// MARK: - Follow / lead

/// A small black capsule just above the bar while the two devices move together.
struct LinkBanner: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        if browser.mode != .solo {
            let following = browser.mode == .following
            HStack(spacing: 8) {
                LiveDot()
                Text(!browser.sync.connected ? "Reconnecting to \(browser.sync.device)"
                     : following ? "Following \(browser.sync.device)" : "\(browser.sync.device) follows you")
                    .monoLabel(10).foregroundStyle(.white).lineLimit(1)
                if !browser.sync.connected {
                    ProgressView().controlSize(.mini).tint(.white)
                } else if following {
                    Text("Scroll to lead").font(.system(size: 12)).foregroundStyle(Look.secondary)
                } else {
                    Button("Follow") { browser.follow() }
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                }
                Button { browser.stopLink() } label: {
                    PeekIcon(.close, size: 14).foregroundStyle(Look.secondary)
                        .frame(width: 22, height: 22)
                }
                .accessibilityLabel("Stop syncing")
            }
            .padding(.leading, 12).padding(.trailing, 6)
            .frame(height: 32)
            .background(Capsule().fill(.black))
            .overlay(MetalRim(shape: Capsule(), width: 1.2))
            .fixedSize()
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
