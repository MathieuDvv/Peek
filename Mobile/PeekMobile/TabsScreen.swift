import SwiftUI

/// Tabs on both devices. What the Mac shows this second comes first, live, then pins, this phone's tabs
/// as pictures of their pages, and the Mac's others.
struct TabsScreen: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    let openCommand: () -> Void
    @State private var settingsPage: SettingsScreen.Page?

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        let sync = browser.sync
        let others = sync.tabs.filter { !$0.front && !$0.pinned }
        ZStack(alignment: .bottom) {
            Vignette().ignoresSafeArea()

            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        if browser.isPrivate {
                            phoneGrid
                        } else {
                            everyday(sync: sync, others: others)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 110)
                }
            }
            .animation(.spring(duration: 0.35), value: browser.isPrivate)

            bottomBar
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $settingsPage) { SettingsScreen(page: $0) }
    }

    private enum Mode: String, CaseIterable {
        case tabs = "Tabs", privateTabs = "Private"
        var icon: HugeIcon { self == .tabs ? .tab : .incognito }
    }

    private var header: some View {
        PeekScreenHeader {
            PeekSectionPicker(items: Mode.allCases, selection: browser.isPrivate ? .privateTabs : .tabs,
                              title: \.rawValue, icon: \.icon, compact: false) {
                browser.setPrivate($0 == .privateTabs)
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
                         close: { withAnimation(.spring(duration: 0.3)) { browser.close(tab) } })
        }
    }

    private var phoneGrid: some View {
        LazyVGrid(columns: columns, spacing: 10) { phoneTabs }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(browser.isPrivate ? "Private tabs" : "Tabs on iPhone")
    }

    private var separator: some View {
        Rectangle()
            .fill(Look.hairline)
            .frame(width: 56, height: 1)
            .frame(maxWidth: .infinity)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func everyday(sync: SyncLink, others: [MacTab]) -> some View {
        if let front = sync.front {
            LiveMacCard(tab: front, done: { dismiss() })
            separator
        }
        if !sync.pins.isEmpty {
            pinGrid(sync.pins)
            separator
        }
        phoneGrid
        if !others.isEmpty {
            separator
            VStack(spacing: 0) {
                ForEach(others) { tab in
                    Button { browser.open(tab); dismiss() } label: { MacTabRow(tab: tab) }
                        .buttonStyle(.plain)
                    if tab.id != others.last?.id {
                        Rectangle().fill(Look.hairline).frame(height: 0.5).padding(.leading, 50)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.card))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Tabs on \(sync.device)")
        }
    }

    private func pinGrid(_ pins: [MacTab]) -> some View {
        let rowCapacity = 4
        return VStack(spacing: 8) {
            ForEach(Array(stride(from: 0, to: pins.count, by: rowCapacity)), id: \.self) { start in
                HStack(spacing: 8) {
                    ForEach(pins[start..<min(start + rowCapacity, pins.count)]) { pin in
                        Button { browser.open(pin); dismiss() } label: { PinTile(tab: pin) }
                            .buttonStyle(PressStyle())
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pinned tabs")
    }

    /// The same bar as Quick Peek: a new tab starts by typing.
    private var bottomBar: some View {
            HStack(spacing: 8) {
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
                MetalButton(size: 50, action: { dismiss() }) {
                    PeekIcon(.chevronDown, size: 23)
                }
                .accessibilityLabel("Close tabs")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
    }

}

/// The Mac's front tab, this second: framed in its site's color like the Mac window, its title set like
/// the Profile ticket, and a rail showing how far down the Mac is.
struct LiveMacCard: View {
    @Environment(Browser.self) private var browser
    let tab: MacTab
    let done: () -> Void

    var body: some View {
        let progress = browser.sync.scroll[tab.id]?.y ?? 0
        let color = tab.color ?? UIColor(red: 0.15, green: 0.15, blue: 0.16, alpha: 1)
        let ink = color.ink
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(tab.host).monoLabel(10).foregroundStyle(ink.opacity(0.7))
                    Text(tab.title.uppercased()).font(Look.display(28)).foregroundStyle(ink)
                        .lineLimit(3).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                // How far down the Mac is, live.
                GeometryReader { g in
                    ZStack(alignment: .top) {
                        Capsule().fill(ink.opacity(0.15)).frame(width: 3)
                        Capsule().fill(ink).frame(width: 3, height: 22)
                            .offset(y: (g.size.height - 22) * progress)
                            .animation(.linear(duration: 0.15), value: progress)
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(width: 10, height: 92)
            }
            .padding(16)

            HStack(spacing: 8) {
                Text("\(Int((progress * 100).rounded()))% read").monoLabel(10).foregroundStyle(ink.opacity(0.7))
                Spacer()
                Button("Open here") { browser.open(tab); done() }
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(ink)
                    .padding(.horizontal, 14).frame(height: 36)
                    .overlay(Capsule().strokeBorder(ink.opacity(0.3)))
                if browser.sync.connected {
                    MetalCapsule(action: { browser.follow(); done() }) {
                        HStack(spacing: 6) {
                            LiveDot()
                            Text("Follow")
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .background(shape.fill(Color(color)))
        .overlay(MetalRim(shape: shape, width: 2))
    }
}

struct PinTile: View {
    let tab: MacTab
    var body: some View {
        let color = tab.color ?? .darkGray
        RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color(color))
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .overlay {
                if let data = tab.icon, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: 24, height: 24)
                } else {
                    Image(systemName: "rectangle.on.rectangle")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(color.ink)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.white.opacity(0.1)))
            .accessibilityLabel(tab.title)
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

struct MacTabRow: View {
    let tab: MacTab
    var body: some View {
        let color = tab.color ?? .darkGray
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(color)).frame(width: 26, height: 26)
                .overlay(PeekIcon(.tab, size: 15).foregroundStyle(color.ink))
            Text(tab.title).font(.system(size: 15)).foregroundStyle(.white).lineLimit(1)
            Spacer()
            PeekIcon(.arrowUpRight, size: 16).foregroundStyle(Look.tertiary)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}
