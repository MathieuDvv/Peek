import SwiftUI

/// ⌘K for the phone, in Quick Peek's clothes: a black bar with a metal send button rising with the keyboard,
/// and what it can do (suggestions, tabs on both devices, Mac handoff, commands) stacked above it.
/// Like Quick Peek it has two modes: Search goes to the web, Ask asks about the page (answered by the Mac).
struct CommandOverlay: View {
    @Environment(Browser.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isPresented: Bool
    @State private var query: String
    @State private var selection: TextSelection?
    @State private var selectAddressOnFocus: Bool
    let chrome: Namespace.ID
    private let addressToEdit: URL?
    private let openSafari: (URL) -> Void
    private var originalAddress: String? { addressToEdit?.absoluteString }
    @State private var asking: Bool
    @AppStorage(Settings.Key.aiEnabled) private var aiEnabled = true
    @AppStorage(Settings.Key.askModel) private var askModel = "auto"

    init(isPresented: Binding<Bool>, ask: Bool, editing url: URL?, chrome: Namespace.ID, openSafari: @escaping (URL) -> Void) {
        _isPresented = isPresented
        _asking = State(initialValue: ask)
        addressToEdit = url
        self.chrome = chrome
        _selectAddressOnFocus = State(initialValue: url != nil)
        self.openSafari = openSafari
        _query = State(initialValue: url?.absoluteString ?? "")
    }
    @State private var suggestions: [String] = []
    @FocusState private var focused: Bool
    /// The bar's shape arrives first (it's the notch, moving); the dimming, rows and text follow it in.
    @State private var shown = false
    @State private var contentShown = false

    private struct Row: Identifiable {
        let id = UUID()
        let icon: HugeIcon
        let title: String
        var detail: String?
        var live = false
        var keepsOpen = false
        let run: () -> Void
    }

    /// Ask is on unless AI is switched off. In private tabs only on this iPhone's own model: nothing goes to the Mac.
    private var canAsk: Bool { Settings.canAsk(isPrivate: browser.isPrivate, aiEnabled: aiEnabled, askModel: askModel) }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(shown ? 0.45 : 0)
                .ignoresSafeArea()
                .onTapGesture(perform: close)

            VStack(spacing: 8) {
                let rows = self.rows
                if contentShown, !rows.isEmpty {
                    ViewThatFits(in: .vertical) {
                        rowsList(rows)
                        ScrollView { rowsList(rows) }
                    }
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Look.card))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Look.hairline))
                    .animation(Motion.fade, value: suggestions)
                    .transition(.blurRise)
                }
                bar
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
        }
        .onAppear {
            withAnimation(Motion.morph) { shown = true }
            withAnimation(Motion.morph.delay(0.09)) { contentShown = true }
        }
        .environment(\.colorScheme, .dark)
        // Focus once the bar is on screen: asking during the insertion is ignored on a device.
        .task {
            try? await Task.sleep(for: .milliseconds(60))
            focused = true
        }
        .onChange(of: focused) { _, isFocused in
            guard isFocused, selectAddressOnFocus, let originalAddress, query == originalAddress else { return }
            selectAddressOnFocus = false
            selection = TextSelection(range: query.startIndex..<query.endIndex)
        }
        .task(id: asking ? "" : query) { await fetchSuggestions() }
        .onChange(of: canAsk) { _, available in if !available { asking = false } }
    }

    private func rowsList(_ rows: [Row]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                Button { row.run(); if !row.keepsOpen { close() } } label: { rowView(row) }.buttonStyle(.plain)
                if index < rows.count - 1 {
                    Rectangle().fill(Look.hairline).frame(height: 0.5).padding(.leading, 50)
                }
            }
        }
    }

    private var looksLikeAddress: Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.hasPrefix("https://") || q.hasPrefix("http://") || (q.contains(".") && !q.contains(" "))
    }

    private var bar: some View {
        barContent
            .opacity(contentShown ? 1 : 0)
            .blur(radius: contentShown ? 0 : 6)
            .frame(height: 50)
            .background {
                Capsule()
                    .fill(.black)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(contentShown ? 0.1 : 0)))
                    .matchedGeometryEffect(id: "promptBackground", in: chrome)
            }
    }

    private var barContent: some View {
        HStack(spacing: 8) {
            if canAsk {
                // Search or Ask, like Quick Peek's Tab key.
                Button {
                    withAnimation(Motion.snappy) {
                        if !asking, query == originalAddress { query = "" }
                        asking.toggle()
                    }
                } label: {
                    PeekIcon(asking ? .sparkles : .search, size: 19)
                        .foregroundStyle(asking ? Color.black : .white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(asking ? Color.white : Color.white.opacity(0.08)))
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(asking ? "Ask (tap for Search)" : "Search (tap for Ask)")
            }
            TextField("", text: $query, selection: $selection, prompt: Text(placeholder).foregroundStyle(Look.tertiary))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white)
                .tint(Color(red: 0.25, green: 0.5, blue: 1))
                .textInputAutocapitalization(asking ? .sentences : .never)
                .autocorrectionDisabled(!asking)
                .keyboardType(asking ? .default : .webSearch)
                .submitLabel(asking ? .send : .go)
                .focused($focused)
                .onSubmit(go)
            if !query.isEmpty {
                Text(asking ? "– Ask" : looksLikeAddress ? "– Go" : "– Search")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Look.tertiary)
            }
            MetalButton(size: 36, action: go) {
                PeekIcon(.arrowUp, size: 19)
            }
            .accessibilityLabel(asking ? "Ask" : "Go")
        }
        .padding(.leading, canAsk ? 7 : 20)
        .padding(.trailing, 7)
    }

    private var placeholder: String {
        if asking { return browser.active.url == nil ? "Ask anything" : "Ask about this page" }
        return browser.active.url?.displayHost ?? "Search or enter address"
    }

    private var rows: [Row] {
        let sync = browser.sync
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        // Private tabs keep to themselves: no Mac suggestions, nothing sent there.
        let mac = !browser.isPrivate
        var rows: [Row] = []
        let actions = browser.extensions.actions(for: browser.active)
        if asking {
            guard q.isEmpty, browser.active.url != nil else { return [] }
            rows.append(Row(icon: .reader, title: "Summarize this page") { browser.ask("/summarize", shown: "Summarize this page") })
            rows.append(Row(icon: .chatQuestion, title: "What are the key points?") {
                browser.ask("What are the key points of this page?", shown: "What are the key points?")
            })
            return rows
        }
        if !q.isEmpty, query == originalAddress {
            guard let url = addressToEdit, let host = url.host?.lowercased(),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return [] }
            let tab = browser.active
            if MobileBlockerPreferences.blockerEnabled {
                let allowed = tab.bypassesBlocker(for: host)
                rows.append(Row(icon: .shieldOn, title: allowed ? "Enable Blocker for This Site" : "Reload Without Blocker") {
                    tab.toggleBlocker(for: url)
                })
            }
            if mac {
                rows.append(Row(icon: .arrowUpRight, title: "Open in Safari View") { openSafari(url) })
                if sync.connected, SiteCookieTransfer.host(for: url) != nil {
                    rows.append(Row(icon: .shieldOn, title: "Copy Mac Sign-in…") { sync.requestSiteSignIn(url) })
                }
                rows.append(contentsOf: libraryCommands(sync))
            }
            return rows
        }
        if q.isEmpty {
            if mac, let front = sync.front, !(front.url?.samePage(as: browser.active.url) ?? false) {
                rows.append(Row(icon: .tab, title: front.title, detail: "Continue from \(sync.device)", live: true) {
                    browser.follow()
                })
            }
            if mac, browser.active.url != nil, sync.connected {
                rows.append(Row(icon: .arrowUpRight, title: "Open this page on \(sync.device)") {
                    browser.sendToMac(browser.active)
                })
            }
            if canAsk {
                rows.append(Row(icon: .sparkles, title: browser.active.url == nil ? "Ask" : "Ask about this page",
                                keepsOpen: true) { asking = true })
            }
            if browser.active.url != nil {
                rows.append(Row(icon: .search, title: "Find on page") {
                    let tab = browser.active
                    Task { try? await Task.sleep(for: .milliseconds(380)); tab.findOnPage() }
                })
            }
            if !browser.isPrivate, let url = browser.active.url, url.host == "chromewebstore.google.com",
               let storeID = CRX.storeID(from: url.absoluteString) {
                let installed = browser.extensions.isInstalled(source: storeID)
                rows.append(Row(icon: .puzzle, title: installed ? "Update in Peek" : "Add to Peek",
                                detail: "Install this extension on iPhone") {
                    let extensions = browser.extensions
                    extensions.offer { try await extensions.prepareStoreImport(storeID) }
                })
            }
            rows.append(Row(icon: .add, title: "New tab") { browser.newTab() })
            if mac { rows.append(contentsOf: libraryCommands(sync)) }
            if !actions.isEmpty {
                rows.append(Row(icon: .puzzle, title: "Extensions", keepsOpen: true) { query = "Extensions" })
            }
            return rows
        }
        if mac, q == "history" || q == "bookmarks" {
            let pages = q == "history" ? sync.history : sync.bookmarks
            return pages.map { libraryRow($0, bookmark: q == "bookmarks") }
        }
        if q == "extensions", !actions.isEmpty {
            return actions.map { name, context in
                Row(icon: .puzzle, title: name) { context.performAction(for: browser.active) }
            }
        }
        // Open tabs first (switching beats loading), then what the search engine suggests.
        for t in sync.tabs where mac && (t.title.lowercased().contains(q) || t.host.contains(q)) {
            rows.append(Row(icon: .tab, title: t.title, detail: "On \(sync.device) · \(t.host)", live: t.front) {
                browser.open(t)
            })
        }
        for t in browser.tabs where t.id != browser.activeID
            && (t.title.lowercased().contains(q) || (t.url?.displayHost.contains(q) ?? false)) {
            rows.append(Row(icon: .tab, title: t.title, detail: "Switch to tab") { browser.select(t) })
        }
        rows = Array(rows.prefix(2))
        if mac {
            // Pages you've been to on this iPhone first, then the Mac's bookmarks and history.
            let here = browser.history.entries.lazy.filter { $0.matches(q) }.prefix(2)
            for entry in here {
                rows.append(Row(icon: .clock, title: entry.name, detail: "History · \(entry.url.displayHost)") {
                    browser.go(entry.url.absoluteString)
                })
            }
            let seen = Set(here.map(\.url))
            let marked = sync.bookmarks.filter { $0.matches(q) && !seen.contains($0.url) }
            let bookmarkedURLs = Set(marked.map(\.url)).union(seen)
            let visited = sync.history.filter { $0.matches(q) && !bookmarkedURLs.contains($0.url) }
            rows.append(contentsOf: marked.prefix(2).map { libraryRow($0, bookmark: true) })
            rows.append(contentsOf: visited.prefix(max(0, 5 - rows.count)).map { libraryRow($0, bookmark: false) })
        }
        for s in suggestions.prefix(6 - rows.count) {
            rows.append(Row(icon: .search, title: s) { browser.go(s) })
        }
        return rows
    }

    private func libraryCommands(_ sync: SyncLink) -> [Row] {
        var items: [Row] = []
        if !sync.history.isEmpty {
            items.append(Row(icon: .tab, title: "Mac History", keepsOpen: true) { query = "History" })
        }
        if !sync.bookmarks.isEmpty {
            items.append(Row(icon: .tab, title: "Mac Bookmarks", keepsOpen: true) { query = "Bookmarks" })
        }
        return items
    }

    private func libraryRow(_ page: SyncedPage, bookmark: Bool) -> Row {
        Row(icon: .tab, title: page.name, detail: bookmark ? "Mac Bookmark" : "Mac History") {
            browser.go(page.url.absoluteString)
        }
    }

    private func rowView(_ row: Row) -> some View {
        HStack(spacing: 12) {
            PeekIcon(row.icon, size: 20).foregroundStyle(Look.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).font(.system(size: 15, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                if let detail = row.detail {
                    HStack(spacing: 5) {
                        if row.live { LiveDot() }
                        Text(detail).monoLabel(9.5).foregroundStyle(Look.tertiary).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    /// The search engine's own suggestions, as you type (the same endpoints the Mac uses).
    private func fetchSuggestions() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !asking, !q.isEmpty, q != originalAddress,
              !["history", "bookmarks", "extensions"].contains(q.lowercased()), !looksLikeAddress || q.count < 4 else { suggestions = []; return }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let found = await Settings.searchEngine.suggestions(for: q)
        guard !Task.isCancelled else { return }
        suggestions = found.filter { $0.lowercased() != q.lowercased() }
    }

    private func go() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        if asking { browser.ask(q) } else { browser.go(q) }
        close()
    }

    private func close() {
        focused = false
        withAnimation(reduceMotion ? nil : Motion.morph) { isPresented = false }
    }
}
