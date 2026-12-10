import SwiftUI

/// Tabs on both devices: this phone's as pictures of their pages, then the Mac's as a compact list (what it
/// shows this second first, live, then its pins and the rest).
struct TabsScreen: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    let openCommand: () -> Void
    @State private var settingsPage: SettingsScreen.Page?
    /// History or Downloads, over the tabs; nil shows the tabs (everyday or private).
    @State private var panel: Mode?
    private var showHistory: Bool { panel == .history }
    @State private var historyQuery = ""
    @State private var confirmClear = false

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        let sync = browser.sync
        ZStack(alignment: .bottom) {
            Vignette().ignoresSafeArea()

            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        if panel == .history {
                            HistoryView(done: { dismiss() }, query: $historyQuery)
                                .transition(.blurFade)
                        } else if panel == .downloads {
                            DownloadsView().transition(.blurFade)
                        } else if browser.isPrivate {
                            phoneGrid.transition(.blurFade)
                        } else {
                            everyday(sync: sync).transition(.blurFade)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 110)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .animation(Motion.morph, value: browser.isPrivate)
            .animation(Motion.morph, value: panel)

            bottomBar
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $settingsPage) { SettingsScreen(page: $0) }
    }

    private enum Mode: String, CaseIterable {
        case tabs = "Tabs", privateTabs = "Private", history = "History", downloads = "Downloads"
        var icon: HugeIcon {
            switch self {
            case .tabs: .tab
            case .privateTabs: .incognito
            case .history: .clock
            case .downloads: .download
            }
        }
    }

    private var mode: Mode { panel ?? (browser.isPrivate ? .privateTabs : .tabs) }

    private var header: some View {
        PeekScreenHeader {
            PeekSectionPicker(items: Mode.allCases, selection: mode,
                              title: \.rawValue, icon: \.icon, compact: false, iconOnlyUnselected: true) {
                if $0 == .history || $0 == .downloads {
                    panel = $0
                } else {
                    panel = nil
                    browser.setPrivate($0 == .privateTabs)
                }
            }
        } trailing: {
            MetalButton(size: 40, action: { settingsPage = .profile }) {
                PeekIcon(.settings, size: 22)
            }
            .accessibilityLabel("Settings")
        }
    }

    @ViewBuilder private var phoneTabs: some View {
        ForEach(browser.tabs) { tab in
            PhoneTabCard(tab: tab, active: tab.id == browser.activeID, onMac: browser.isOnMac(tab),
                         select: { browser.select(tab); dismiss() },
                         close: { withAnimation(Motion.snappy) { browser.close(tab) } })
                .transition(.scale(scale: 0.85).combined(with: .opacity))
        }
    }

    private var phoneGrid: some View {
        LazyVGrid(columns: columns, spacing: 10) { phoneTabs }
            .animation(Motion.snappy, value: browser.tabs.map(\.id))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(browser.isPrivate ? "Private tabs" : "Tabs on iPhone")
    }

    /// This phone's tabs, then the Mac's as a compact list among them: what it shows now (live, to follow),
    /// its pins, then the rest.
    @ViewBuilder private func everyday(sync: SyncLink) -> some View {
        phoneGrid
        let mac = (sync.front.map { [$0] } ?? []) + sync.pins.filter { !$0.front } + sync.tabs.filter { !$0.front && !$0.pinned }
        if !mac.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    PeekIcon(.phone, size: 12)
                    Text("On \(sync.device)").monoLabel(10)
                    Spacer()
                    Text("\(mac.count)").font(.system(size: 11, weight: .medium, design: .monospaced))
                }
                .foregroundStyle(Look.secondary)
                .padding(.horizontal, 14)
                VStack(spacing: 0) {
                    ForEach(mac) { tab in
                        Button { browser.open(tab); dismiss() } label: {
                            MacTabRow(tab: tab, progress: tab.front ? sync.scroll[tab.id]?.y : nil,
                                      follow: tab.front && sync.connected ? { browser.follow(); dismiss() } : nil)
                        }
                        .buttonStyle(.plain)
                        if tab.id != mac.last?.id {
                            Rectangle().fill(Look.hairline).frame(height: 0.5).padding(.leading, 50)
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.card))
            }
            .padding(.top, 6)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tabs on \(sync.device)")
        }
    }

    /// The same bar as Quick Peek: a new tab starts by typing. On History, clearing it.
    private var bottomBar: some View {
            HStack(spacing: 8) {
                if showHistory {
                    Button { confirmClear = true } label: {
                        HStack(spacing: 10) {
                            PeekIcon(.delete, size: 20)
                            Text("Clear history").font(.system(size: 16, weight: .medium))
                            Spacer()
                        }
                        .foregroundStyle(browser.history.entries.isEmpty ? Look.tertiary : Look.secondary)
                        .padding(.horizontal, 18)
                        .frame(height: 50)
                        .background(Capsule().fill(.black))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
                    }
                    .buttonStyle(PressStyle())
                    .disabled(browser.history.entries.isEmpty)
                    .transition(.blurFade)
                    .confirmationDialog("Clear history on this iPhone", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("The last hour", role: .destructive) { clear(since: Date().addingTimeInterval(-3600)) }
                        Button("Today", role: .destructive) { clear(since: Calendar.current.startOfDay(for: Date())) }
                        Button("All history", role: .destructive) { clear(since: nil) }
                    } message: {
                        Text("Cookies and the Mac’s history stay as they are.")
                    }
                } else if panel == .downloads {
                    Button {
                        // The Files app, opened on Peek's Downloads folder.
                        if let url = URL(string: "shareddocuments://" + Downloads.folder.path(percentEncoded: true)) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            PeekIcon(.folder, size: 20)
                            Text("Show in Files").font(.system(size: 16, weight: .medium))
                            Spacer()
                        }
                        .foregroundStyle(Look.secondary)
                        .padding(.horizontal, 18)
                        .frame(height: 50)
                        .background(Capsule().fill(.black))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
                    }
                    .buttonStyle(PressStyle())
                    .transition(.blurFade)
                } else {
                Button {
                    browser.newTab()
                    dismiss()
                    openCommand()
                } label: {
                    HStack(spacing: 10) {
                        PeekIcon(.add, size: 20)
                        Text(browser.isPrivate ? "New private tab" : "New tab").font(.system(size: 16, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(Look.secondary)
                    .padding(.horizontal, 18)
                    .frame(height: 50)
                    .background(Capsule().fill(.black))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.1)))
                }
                .buttonStyle(PressStyle())
                .transition(.blurFade)
                }
                MetalButton(size: 50, action: { dismiss() }) {
                    PeekIcon(.chevronDown, size: 23)
                }
                .accessibilityLabel("Close tabs")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .animation(Motion.morph, value: panel)
    }

    private func clear(since date: Date?) {
        withAnimation(Motion.snappy) { browser.history.clear(since: date) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

}

/// A phone tab as a small Peek window: the site's color as the frame, a picture of the page inside.
struct PhoneTabCard: View {
    let tab: PageTab
    let active: Bool
    let onMac: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        let frame = tab.url == nil ? UIColor.black : (tab.color ?? Look.noColorFrame)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        Button(action: select) {
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    if onMac { LiveDot() }
                    Text(tab.url?.displayHost ?? "New tab").monoLabel(9).foregroundStyle(frame.ink.opacity(0.8)).lineLimit(1)
                    Spacer(minLength: 22)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                preview
                    .frame(height: 170)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .padding([.horizontal, .bottom], 4)
            }
            .background(shape.fill(Color(frame)))
            .overlay {
                if active { MetalRim(shape: shape, width: 2) }
                else { shape.strokeBorder(Color.white.opacity(0.08)) }
            }
        }
        .buttonStyle(PressStyle())
        .overlay(alignment: .topTrailing) {
            Button(action: close) {
                PeekIcon(.close, size: 12).foregroundStyle(frame.ink.opacity(0.8))
                    .frame(width: 28, height: 28)
            }
            .accessibilityLabel("Close \(tab.title)")
        }
    }

    @ViewBuilder private var preview: some View {
        if tab.url == nil, tab.isPrivate {
            ZStack {
                Color.black
                PeekIcon(.incognito, size: 30).foregroundStyle(Look.secondary)
            }
        } else if tab.url == nil {
            ZStack { Vignette(); GlobeView().frame(width: 90, height: 90) }
        } else if let image = tab.snapshot {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ZStack {
                Color.white
                Text(tab.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.black.opacity(0.6))
                    .lineLimit(3).padding(10)
            }
        }
    }
}

/// A Mac tab as one line: its icon in its site's color, title and host; the front one live, with Follow.
struct MacTabRow: View {
    let tab: MacTab
    /// How far down the Mac is, for the tab it shows now.
    var progress: Double?
    var follow: (() -> Void)?

    var body: some View {
        let color = tab.color ?? .darkGray
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(color)).frame(width: 26, height: 26)
                .overlay {
                    if let data = tab.icon, let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFit().frame(width: 15, height: 15)
                    } else {
                        PeekIcon(.tab, size: 15).foregroundStyle(color.ink)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title.isEmpty ? tab.host : tab.title).font(.system(size: 14.5)).foregroundStyle(.white).lineLimit(1)
                HStack(spacing: 5) {
                    if tab.front { LiveDot() }
                    if tab.pinned { Image(systemName: "pin.fill").font(.system(size: 8.5)) }
                    Text(tab.host).lineLimit(1)
                    if let progress { Text("· \(Int((progress * 100).rounded()))%") }
                }
                .font(.system(size: 11.5)).foregroundStyle(Look.tertiary)
            }
            Spacer(minLength: 6)
            if let follow {
                Button(action: follow) {
                    Text("Follow").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 11).frame(height: 28)
                        .background(Capsule().fill(.black))
                        .overlay(MetalRim(shape: Capsule(), width: 1))
                }
                .buttonStyle(PressStyle())
            } else {
                PeekIcon(.arrowUpRight, size: 15).foregroundStyle(Look.tertiary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}
