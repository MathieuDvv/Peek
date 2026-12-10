import SwiftUI

/// The History page of the tab switcher: where you've been on this iPhone, by day, and what you read on
/// the Mac. Searchable; tap to open, hold for more.
struct HistoryView: View {
    @Environment(Browser.self) private var browser
    let done: () -> Void
    @Binding var query: String
    @FocusState private var searching: Bool

    private var q: String { query.trimmingCharacters(in: .whitespaces) }

    private var days: [(title: String, entries: [MobileHistory.Entry])] {
        let entries = q.isEmpty ? browser.history.entries : browser.history.entries.filter { $0.matches(q) }
        let calendar = Calendar.current
        var groups: [(Date, [MobileHistory.Entry])] = []
        for entry in entries.prefix(600) {
            let day = calendar.startOfDay(for: entry.date)
            if groups.last?.0 == day { groups[groups.count - 1].1.append(entry) } else { groups.append((day, [entry])) }
        }
        return groups.map { day, entries in
            let title = calendar.isDateInToday(day) ? "Today"
                : calendar.isDateInYesterday(day) ? "Yesterday"
                : day.formatted(.dateTime.weekday(.wide).day().month(.wide))
            return (title, entries)
        }
    }

    private var macPages: [SyncedPage] {
        let pages = browser.sync.history
        return Array((q.isEmpty ? pages : pages.filter { $0.matches(q) }).prefix(q.isEmpty ? 12 : 40))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            searchField
            let days = self.days
            if days.isEmpty, macPages.isEmpty {
                empty
            }
            ForEach(days, id: \.title) { day in
                section(day.title) {
                    ForEach(day.entries) { entry in
                        row(title: entry.name, url: entry.url,
                            detail: entry.date.formatted(date: .omitted, time: .shortened)) {
                            withAnimation(Motion.snappy) { browser.history.remove(entry) }
                        }
                    }
                }
            }
            if !macPages.isEmpty {
                section("On \(browser.sync.device)", live: browser.sync.connected) {
                    ForEach(macPages) { page in
                        row(title: page.name, url: page.url, detail: nil, delete: nil)
                    }
                }
            }
        }
        .animation(Motion.snappy, value: q)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            PeekIcon(.search, size: 18).foregroundStyle(Look.secondary)
            TextField("", text: $query, prompt: Text("Search history").foregroundStyle(Look.tertiary))
                .font(.system(size: 16))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searching)
            if !query.isEmpty {
                Button { query = "" } label: {
                    PeekIcon(.cancelCircle, size: 18).foregroundStyle(Look.secondary)
                }
                .accessibilityLabel("Clear search")
                .transition(.blurFade)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .overlay(Capsule().strokeBorder(searching ? Color.white.opacity(0.25) : Look.hairline))
        .animation(Motion.snappy, value: searching)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            PeekIcon(.clock, size: 34).foregroundStyle(Look.tertiary)
            Text(q.isEmpty ? "No history yet" : "Nothing matches “\(q)”")
                .monoLabel(11).foregroundStyle(Look.secondary)
            if q.isEmpty {
                Text("Pages you visit in everyday tabs show up here. Private tabs leave none.")
                    .font(.system(size: 13)).foregroundStyle(Look.tertiary).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 70)
        .transition(.blurFade)
    }

    private func section<Content: View>(_ title: String, live: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if live { LiveDot() }
                Text(title).monoLabel(10).foregroundStyle(Look.secondary)
            }
            .padding(.leading, 14)
            VStack(spacing: 0) {
                Group(subviews: content()) { rows in
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        row
                        if i < rows.count - 1 {
                            Rectangle().fill(Look.hairline).frame(height: 0.5).padding(.leading, 52)
                        }
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.card))
        }
        .transition(.blurRise)
    }

    private func row(title: String, url: URL, detail: String?, delete: (() -> Void)?) -> some View {
        Button { open(url) } label: {
            HStack(spacing: 12) {
                SiteTile(url: url)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                    Text(url.displayHost).font(.system(size: 12.5)).foregroundStyle(Look.secondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                if let detail {
                    Text(detail).font(.system(size: 11.5, weight: .medium, design: .monospaced)).foregroundStyle(Look.tertiary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { open(url) } label: { Label("Open", systemImage: "arrow.up.right") }
            Button { browser.newTab(url); done() } label: { Label("Open in New Tab", systemImage: "plus.square.on.square") }
            Button { UIPasteboard.general.url = url } label: { Label("Copy Link", systemImage: "link") }
            ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
            if let delete {
                Button(role: .destructive, action: delete) { Label("Remove from History", systemImage: "trash") }
            }
        } preview: {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                Text(url.absoluteString).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
            }
            .padding(16)
            .frame(width: 300, alignment: .leading)
        }
    }

    /// History opens in an everyday tab: the one you're on if it's empty, otherwise a new one.
    private func open(_ url: URL) {
        if browser.isPrivate { browser.setPrivate(false) }
        if browser.active.url == nil { browser.active.load(url) } else { browser.newTab(url) }
        done()
    }
}

/// A site's letter on a quiet tile.
struct SiteTile: View {
    let url: URL

    private var initial: String {
        let parts = (url.host ?? "").lowercased().split(separator: ".").filter { !["www", "m", "en", "mobile"].contains($0) }
        let name = parts.count > 1 ? parts[parts.count - 2] : parts.first ?? ""
        return String(name.prefix(1)).uppercased()
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.white.opacity(0.08))
            .frame(width: 28, height: 28)
            .overlay(Text(initial).font(Look.display(15)).foregroundStyle(.white.opacity(0.85)))
    }
}
