import AuthenticationServices
import SwiftUI
import WebKit

/// Settings, laid out like Peek's on the Mac (SettingsView.swift): a pill of pages whose selection is a dark
/// face ringed in liquid metal, grouped cards with mono section labels and notes under them, and the
/// Profile pass on the first page.
struct SettingsScreen: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    enum Page: String, CaseIterable, Identifiable {
        case profile = "Profile", sync = "Sync", general = "General", extensions = "Extensions", privacy = "Privacy", ai = "AI"
        var id: String { rawValue }
        var icon: HugeIcon {
            switch self {
            case .profile: .ticket
            case .general: .settings
            case .sync: .phone
            case .extensions: .puzzle
            case .privacy: .shieldOn
            case .ai: .sparkles
            }
        }
    }

    @State private var page: Page
    @State private var showPairing = false
    @State private var pairingCode = ""

    init(page: Page = .profile) { _page = State(initialValue: page) }
    @AppStorage(Settings.Key.search) private var search = Settings.SearchEngine.google.rawValue
    @AppStorage(Settings.Key.shrinkNotch) private var shrinkNotch = true
    @AppStorage(Settings.Key.aiEnabled) private var aiEnabled = true
    @AppStorage(Settings.Key.askModel) private var askModel = "auto"
    @AppStorage(Settings.Key.ticketName) private var ticketName = ""
    @AppStorage(Settings.Key.syncCookies) private var syncCookies = true
    @State private var clearedHistory = false
    @State private var clearedData = false
    @State private var passkeyManager = ASAuthorizationWebBrowserPublicKeyCredentialManager()
    @State private var passkeyAccess: ASAuthorizationWebBrowserPublicKeyCredentialManager.AuthorizationState?
    @State private var requestingPasskeyAccess = false
    @AppStorage(MobileBlockerPreferences.enabledKey) private var blockerEnabled = true
    @State private var blockerStatus = ContentBlocker.shared.statusText

    var body: some View {
        VStack(spacing: 0) {
            PeekScreenHeader {
                PeekSectionPicker(items: Page.allCases, selection: page, title: \.rawValue, icon: \.icon) { page = $0 }
            } trailing: {
                MetalButton(size: 40, action: { dismiss() }) { PeekIcon(.close, size: 16) }
                    .accessibilityLabel("Close")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    // The nav shows icons only; the page names itself here.
                    Text(page.rawValue.uppercased()).font(Look.display(34)).padding(.leading, 4)
                    switch page {
                    case .profile: profilePage
                    case .general: generalPage
                    case .sync: syncPage
                    case .extensions: extensionsPage
                    case .privacy: privacyPage
                    case .ai: aiPage
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 40)
                .id(page)
                .transition(.blurRise)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .foregroundStyle(.white)
        .background(Look.frame.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: .blockerListsDidChange)) { _ in
            blockerStatus = ContentBlocker.shared.statusText
        }
        .animation(Motion.morph, value: page)
        .task(id: page) {
            if page == .general {
                isDefaultBrowser = (try? UIApplication.shared.isDefault(.webBrowser)) ?? false
            }
            if page == .privacy { refreshPasskeyAccess() }
            if page == .extensions { browser.sync.requestExtensions() }
        }
        .modifier(ExtensionPrompts(extensions: browser.extensions, active: true))
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, page == .privacy { refreshPasskeyAccess() }
        }
        .onChange(of: syncCookies) { _, _ in browser.sync.updateCookieSync() }
        .onChange(of: blockerEnabled) { _, enabled in
            if enabled { ContentBlocker.shared.start() }
            ContentBlocker.shared.reapplyAll()
        }
        .alert("Connect to Peek", isPresented: $showPairing) {
            TextField("Pairing code", text: $pairingCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Connect") { browser.sync.pair(with: pairingCode) }
        } message: {
            Text("Enter the code from Settings › Sync in Peek on your Mac.")
        }
    }

    /// Whether iOS opens web links in Peek (asked only while General is showing; iOS limits how often).
    @State private var isDefaultBrowser = false

    // MARK: Pages

    @ViewBuilder private var profilePage: some View {
        PassView(name: ticketName, browser: browser)
            .frame(maxWidth: 340)
            .frame(maxWidth: .infinity)
        SettingsSection("Ticket") {
            SettingsRow("Name on ticket", detail: "Only shown here") {
                TextField("", text: $ticketName, prompt: Text("Your name").foregroundStyle(Look.tertiary))
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 15))
                    .frame(width: 150)
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
            }
        }
    }

    @ViewBuilder private var generalPage: some View {
        SettingsSection("Defaults", note: "Choose Peek under Default Browser App in its page of the Settings app, and links from every app open here.") {
            SettingsRow("Default browser", detail: isDefaultBrowser ? "Links from other apps open in Peek" : "Open links from other apps in Peek") {
                if isDefaultBrowser {
                    PeekIcon(.shieldOn, size: 18).foregroundStyle(Look.live)
                } else {
                    PeekButton("Settings…") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }
            SettingsRow("Search engine", detail: "And its suggestions as you type") {
                PeekMenu(selection: $search, options: Settings.SearchEngine.allCases.map(\.rawValue))
            }
        }
        SettingsSection("Look", note: "Scrolling down a page narrows the notch to the site's name; scrolling up brings it back.") {
            SettingsRow("Shrink the notch while reading") { PeekToggle(isOn: $shrinkNotch) }
        }
    }

    @ViewBuilder private var syncPage: some View {
        let sync = browser.sync
        SettingsSection(nil, note: "Use the same Apple Account on both devices to sync everyday tabs and Mac pins with iCloud. Nearby sync also lets you follow the Mac live.") {
            SettingsRow("Connect to Peek on Mac", detail: sync.status.isEmpty ? "Enter the code from your Mac" : sync.status,
                        icon: .phone) {
                if sync.hasPairing {
                    PeekButton("Disconnect") {
                        sync.disconnect()
                        if !sync.hasPairing { browser.stopLink() }
                    }
                } else {
                    PeekButton("Connect…") {
                        pairingCode = ""
                        showPairing = true
                    }
                }
            }
            if sync.hasPairing, !sync.cloudStatus.isEmpty {
                SettingsRow("iCloud", detail: sync.cloudStatus) { EmptyView() }
            }
            if sync.hasPairing {
                SettingsRow("Share sign-ins", detail: "Cookies stay in step with your Mac while it’s nearby") {
                    PeekToggle(isOn: $syncCookies)
                }
            }
            if sync.connected || sync.hasCloudTabs {
                SettingsRow("Tabs on \(sync.device)", detail: "\(sync.pins.count) pinned") {
                    Text("\(sync.tabs.count)").font(.system(size: 15, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Look.secondary)
                }
            }
        }
    }

    @State private var storeLink = ""

    @ViewBuilder private var extensionsPage: some View {
        let extensions = browser.extensions
        let sync = browser.sync
        SettingsSection("On this iPhone", note: "Extensions run in everyday tabs; open them from the command bar. Private tabs never run them.") {
            if extensions.installed.isEmpty {
                SettingsRow("No extensions yet", detail: "Bring them over from your Mac or the Chrome Web Store") { EmptyView() }
            }
            ForEach(extensions.installed) { item in
                SettingsRow(item.name, detail: extensions.issues[item.id] ?? (item.enabled ? "On" : "Off"), icon: .puzzle) {
                    HStack(spacing: 8) {
                        if item.enabled, let options = extensions.optionsURL(for: item.id) {
                            Button {
                                _ = browser.openExtensionTab(options, activate: true)
                                dismiss()
                            } label: {
                                PeekIcon(.settings, size: 18).foregroundStyle(Look.secondary)
                                    .frame(width: 36, height: 36)
                                    .background(Circle().fill(Color.white.opacity(0.08)))
                            }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("\(item.name) options")
                        }
                        PeekToggle(isOn: Binding(get: { item.enabled }, set: { extensions.setEnabled($0, for: item.id) }))
                    }
                }
                .contextMenu {
                    Button(role: .destructive) { try? extensions.remove(item.id) } label: { Label("Remove", systemImage: "trash") }
                }
            }
        }
        if sync.connected {
            let missing = sync.macExtensions.filter { !extensions.isInstalled(source: $0.id) }
            SettingsSection("From \(sync.device)", note: sync.macExtensions.isEmpty ? "Peek on your Mac has no extensions." : "Store extensions come fresh from the Chrome Web Store; others are copied from your Mac.") {
                if !sync.macExtensions.isEmpty, missing.isEmpty {
                    SettingsRow("All here", detail: "Every extension on your Mac is on this iPhone") { EmptyView() }
                }
                ForEach(missing) { ext in
                    SettingsRow(ext.name, detail: ext.fromStore ? "Chrome Web Store" : "Copied from \(sync.device)", icon: .puzzle) {
                        if extensions.fetching.contains(ext.id) {
                            ProgressView().tint(.white)
                        } else {
                            PeekButton("Add") { extensions.offer { try await extensions.prepareMacImport(ext, sync: sync) } }
                        }
                    }
                }
            }
        }
        SettingsSection("Chrome Web Store", note: "Paste an extension’s store link, or open the store and choose Add to Peek from the command bar on its page.") {
            SettingsRow("Store link", detail: nil) {
                HStack(spacing: 8) {
                    TextField("chromewebstore.google.com/…", text: $storeLink)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.system(size: 14)).frame(minWidth: 120)
                    if extensions.fetching.isEmpty {
                        PeekButton("Add") {
                            let link = storeLink
                            storeLink = ""
                            extensions.offer { try await extensions.prepareStoreImport(link) }
                        }
                        .disabled(CRX.storeID(from: storeLink) == nil)
                    } else {
                        ProgressView().tint(.white).frame(width: 54)
                    }
                }
            }
            SettingsRow("Browse the store", detail: "Opens in a new tab") {
                PeekButton("Open") {
                    browser.newTab(URL(string: "https://chromewebstore.google.com/category/extensions"))
                    dismiss()
                }
            }
        }
    }

    @ViewBuilder private var privacyPage: some View {
        SettingsSection("Sign-in") {
            SettingsRow("Passkeys", detail: passkeyDetail) {
                if passkeyAccess == .notDetermined {
                    PeekButton("Allow…", action: requestPasskeyAccess)
                        .disabled(requestingPasskeyAccess)
                }
            }
        }
        SettingsSection("Blocker") {
            SettingsRow("Block ads and trackers", icon: .shieldOn) { PeekToggle(isOn: $blockerEnabled) }
            if blockerEnabled {
                SettingsRow("Filter lists", detail: blockerStatus) {
                    PeekButton("Update") { ContentBlocker.shared.update(force: true) }
                }
            }
        }
        SettingsSection("Private tabs", note: "Private tabs keep cookies and storage in memory only, leave no history and never sync.") {
            SettingsRow("Close private tabs", detail: "\(browser.privateTabCount) open") {
                PeekButton("Close") { browser.closePrivateTabs() }
                    .disabled(browser.privateTabCount == 0)
            }
        }
        SettingsSection("History", note: "Pages you visit in everyday tabs, on this iPhone only.") {
            SettingsRow("Clear history", detail: clearedHistory ? "Cleared" : "\(browser.history.entries.count) visits") {
                PeekButton("Clear") {
                    browser.history.clear()
                    clearedHistory = true
                }
                .disabled(browser.history.entries.isEmpty)
            }
        }
        SettingsSection("Site data") {
            SettingsRow("Website data", detail: clearedData ? "Cleared" : "Cookies and storage from every site") {
                PeekButton("Clear…") {
                    let store = WKWebsiteDataStore.default()
                    store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                        clearedData = true
                    }
                }
            }
        }
    }

    private var passkeyDetail: String {
        switch passkeyAccess {
        case .authorized: "Passkey access is allowed"
        case .denied: "iOS hasn’t allowed Peek to use passkeys"
        case .notDetermined: "Allow Peek to use passkeys on websites"
        default: "Checking access…"
        }
    }

    private func refreshPasskeyAccess() {
        passkeyAccess = passkeyManager.authorizationStateForPlatformCredentials
    }

    private func requestPasskeyAccess() {
        guard !requestingPasskeyAccess else { return }
        requestingPasskeyAccess = true
        passkeyManager.requestAuthorizationForPublicKeyCredentials { access in
            Task { @MainActor in
                passkeyAccess = access
                requestingPasskeyAccess = false
            }
        }
    }

    @ViewBuilder private var aiPage: some View {
        SettingsSection(nil, note: "Off, Peek is a plain browser: Ask disappears from the command bar and nothing AI-related runs.") {
            SettingsRow("AI features", detail: "Ask about pages, summaries", icon: .sparkles) { PeekToggle(isOn: $aiEnabled) }
        }
        if aiEnabled {
            SettingsSection("Ask", note: askNote) {
                SettingsRow("Answers from", detail: askStatus) {
                    PeekSegments(selection: $askModel, options: [("auto", "Auto"), ("mac", "Mac"), ("device", "iPhone")])
                }
            }
        }
    }

    private var askStatus: String {
        if askModel == "auto" { return "Mac when ready, otherwise iPhone" }
        if askModel == "device" { return OnDeviceAsk.unavailableReason ?? "Apple Intelligence, on this iPhone" }
        let sync = browser.sync
        guard sync.connected else { return "Peek on your Mac isn't connected" }
        return sync.askReady ? "\(sync.device) · \(sync.askModel)" : "Set up Ask in Peek on \(sync.device) (Settings › AI)"
    }

    private var askNote: String {
        if askModel == "auto" { return "Ask uses Apple Intelligence on iPhone when the Mac can’t answer, and in private tabs." }
        return askModel == "device"
            ? "Apple's on-device model answers here: questions and pages never leave this iPhone, and Ask works in private tabs too. It reads less of a long page and can't search the web."
            : "Your Mac answers with the model chosen in its Settings › AI: your ChatGPT plan, or Apple's on-device model there. The page you're on goes with the question."
    }
}

// MARK: - Building blocks, after the Mac's

/// A titled group: mono uppercase label, a card of rows, and an optional note under it.
struct SettingsSection<Content: View>: View {
    let title: String?
    let note: String?
    @ViewBuilder let content: Content

    init(_ title: String?, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.system(size: 10, weight: .semibold, design: .monospaced)).kerning(0.8)
                    .textCase(.uppercase).foregroundStyle(Look.secondary).padding(.leading, 14)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        row
                        if i < rows.count - 1 {
                            Rectangle().fill(Look.hairline).frame(height: 0.5).padding(.leading, 14)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.055)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
            if let note {
                Text(note).font(.system(size: 12)).foregroundStyle(Look.secondary)
                    .padding(.horizontal, 14).padding(.top, 1)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Title, detail under it, the control on the right; a metal icon tile for a page's main switch.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var detail: String?
    var icon: HugeIcon?
    @ViewBuilder let trailing: Trailing

    init(_ title: String, detail: String? = nil, icon: HugeIcon? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 11) {
            if let icon {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black)
                    MetalRim(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), width: 1.2)
                    PeekIcon(icon, size: 18).foregroundStyle(.white)
                }
                .frame(width: 32, height: 32)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .medium)).lineLimit(1)
                if let detail {
                    Text(detail).font(.system(size: 12.5)).foregroundStyle(Look.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 54)
    }
}

/// The Mac's PeekSwitch: on is a dark face in a metal ring with a white knob; off is a quiet gray track.
struct PeekToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            withAnimation(.spring(duration: 0.3, bounce: 0.2)) { isOn.toggle() }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? Color.black : Color.white.opacity(0.12))
                if isOn { MetalRim(shape: Capsule(), width: 1.5) }
                Circle().fill(isOn ? Color.white : Color.white.opacity(0.75))
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .padding(3)
            }
            .frame(width: 46, height: 28)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// The Mac's PeekSegments: a few choices, the chosen one a dark face with a metal rim.
struct PeekSegments: View {
    @Binding var selection: String
    let options: [(value: String, title: String)]
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                Button {
                    withAnimation(.spring(duration: 0.3, bounce: 0.15)) { selection = option.value }
                } label: {
                    Text(option.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
                        .foregroundStyle(selection == option.value ? .white : Look.secondary)
                        .padding(.horizontal, 11).frame(height: 30)
                        .background {
                            if selection == option.value {
                                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.black)
                                    .overlay(MetalRim(shape: RoundedRectangle(cornerRadius: 7, style: .continuous), width: 1.2))
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.07)))
    }
}

/// The Mac's PeekMenuButton: the current choice and a chevron, opening a menu.
struct PeekMenu: View {
    @Binding var selection: String
    let options: [String]

    var body: some View {
        Menu {
            Picker("", selection: $selection) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(selection).font(.system(size: 14, weight: .medium))
                PeekIcon(.chevronDown, size: 14, stroke: 1.8)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
        }
    }
}

/// A plain Peek button: a quiet rounded fill, like "Save Image…" on the Mac.
struct PeekButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 14).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(PressStyle())
        .opacity(enabled ? 1 : 0.4)
    }
}

// MARK: - The pass

/// The Profile pass from the Mac (TicketView), for this iPhone: a dark card with a metal rim, printed like a
/// logistics label, with a pass number up its edge, local stats, a halftone band and a barcode stub.
struct PassView: View {
    let name: String
    let browser: Browser

    private var number: String {
        // A stable hash (FNV-1a): the same name prints the same pass every launch.
        var h: UInt64 = 0xcbf29ce484222325
        for b in (name.isEmpty ? "peek" : name).utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h % 9000 + 1000)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                // The pass number, up the left edge.
                Text(number)
                    .font(Look.display(64))
                    .foregroundStyle(LinearGradient(colors: [.white, Color(white: 0.55), .white],
                                                    startPoint: .top, endPoint: .bottom))
                    .fixedSize()
                    .rotationEffect(.degrees(-90))
                    .frame(width: 70, height: 250)
                    .overlay(alignment: .trailing) { Rectangle().fill(Color.white.opacity(0.12)).frame(width: 0.5) }

                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Peek").font(.system(size: 10, weight: .bold, design: .monospaced)).kerning(0.8).textCase(.uppercase)
                            Text("Operator pass").font(.system(size: 10, weight: .medium, design: .monospaced)).kerning(0.8)
                                .textCase(.uppercase).foregroundStyle(Look.secondary)
                        }
                        Spacer()
                        GlobeView(period: 60).frame(width: 40, height: 40)
                    }
                    Text((name.isEmpty ? "Your name" : name).uppercased())
                        .font(Look.display(30)).lineLimit(2).minimumScaleFactor(0.6)
                        .foregroundStyle(name.isEmpty ? Look.tertiary : .white)
                        .padding(.top, 14)

                    Rectangle().fill(Color.white.opacity(0.15)).frame(height: 0.5).padding(.top, 14)
                    Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                        GridRow {
                            stat("Since", Settings.firstLaunch.formatted(.dateTime.day(.twoDigits).month(.twoDigits).year(.twoDigits)))
                            stat("Tabs open", "\(browser.tabs.count + browser.privateTabCount)")
                        }
                        GridRow {
                            stat("Synced with", browser.sync.connected ? browser.sync.device : "—")
                            stat("Build", "0.1")
                        }
                    }
                    Halftone().frame(height: 56).padding(.top, 10)
                }
                .padding(.leading, 14)
                .padding([.top, .trailing], 16)
            }

            // Perforation, then the stub.
            HStack(spacing: 4) {
                ForEach(0..<40, id: \.self) { _ in Rectangle().fill(Color.white.opacity(0.25)).frame(width: 4, height: 1) }
            }
            .frame(maxWidth: .infinity)
            .clipped()
            .padding(.vertical, 14)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Barcode(seed: number).frame(width: 170, height: 46)
                    Text("PK-\(number)-26 · Admit one browser").font(.system(size: 8.5, weight: .medium, design: .monospaced))
                        .kerning(0.6).textCase(.uppercase).foregroundStyle(Look.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: -6) {
                    Text("P").font(Look.display(30))
                    Text("01").font(Look.display(38))
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
        }
        .background(shape.fill(LinearGradient(colors: [Color(white: 0.13), Color(white: 0.04)], startPoint: .top, endPoint: .bottom)))
        .overlay(MetalRim(shape: shape, width: 2))
        .clipShape(shape)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 8.5, weight: .semibold, design: .monospaced)).kerning(0.7).textCase(.uppercase)
                .foregroundStyle(Look.secondary)
            Text(value).font(Look.display(20)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.15)).frame(height: 0.5) }
    }
}

/// A true halftone band: a dot in every cell, its size rising toward the corner.
private struct Halftone: View {
    var body: some View {
        Canvas { ctx, size in
            let cell: CGFloat = 5
            var dots = Path()
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = 0
                while x < size.width {
                    let v = min(1, (x / size.width) * 0.7 + (1 - y / size.height) * 0.45)
                    if v > 0.05 {
                        let d = cell * 1.05 * sqrt(v)
                        dots.addEllipse(in: CGRect(x: x + (cell - d) / 2, y: y + (cell - d) / 2, width: d, height: d))
                    }
                    x += cell
                }
                y += cell
            }
            ctx.fill(dots, with: .linearGradient(Gradient(colors: [Color(white: 0.55), .white, Color(white: 0.7)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
        }
        .accessibilityHidden(true)
    }
}

/// Bars from the pass number, so each pass prints its own.
private struct Barcode: View {
    let seed: String
    var body: some View {
        Canvas { ctx, size in
            var rng = (UInt64(seed) ?? 4099) | 1
            var x: CGFloat = 0
            while x < size.width {
                rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
                let w = CGFloat(rng % 3 + 1)
                let gap = CGFloat((rng >> 8) % 3 + 1)
                ctx.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(.white))
                x += w + gap
            }
        }
        .accessibilityHidden(true)
    }
}
