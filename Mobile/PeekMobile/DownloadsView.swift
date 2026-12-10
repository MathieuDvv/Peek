import QuickLook
import SwiftUI

/// The Downloads page of the tab switcher: what's coming in now, with its progress, then every file in
/// Peek's Downloads folder. Tap to preview; hold to share or delete.
struct DownloadsView: View {
    @Environment(Browser.self) private var browser
    @State private var preview: URL?

    private var downloads: Downloads { browser.downloads }

    private var days: [(title: String, files: [Downloads.File])] {
        let calendar = Calendar.current
        var groups: [(Date, [Downloads.File])] = []
        for file in downloads.files {
            let day = calendar.startOfDay(for: file.date)
            if groups.last?.0 == day { groups[groups.count - 1].1.append(file) } else { groups.append((day, [file])) }
        }
        return groups.map { day, files in
            let title = calendar.isDateInToday(day) ? "Today"
                : calendar.isDateInYesterday(day) ? "Yesterday"
                : day.formatted(.dateTime.weekday(.wide).day().month(.wide))
            return (title, files)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !downloads.active.isEmpty {
                section("Downloading") {
                    ForEach(downloads.active) { item in activeRow(item) }
                }
            }
            ForEach(days, id: \.title) { day in
                section(day.title) {
                    ForEach(day.files) { file in fileRow(file) }
                }
            }
            if downloads.active.isEmpty, downloads.files.isEmpty { empty }
        }
        .animation(Motion.snappy, value: downloads.files)
        .animation(Motion.snappy, value: downloads.active.map(\.id))
        .onAppear { downloads.refresh() }
        .quickLookPreview($preview, in: downloads.files.map(\.url))
    }

    private var empty: some View {
        VStack(spacing: 12) {
            PeekIcon(.download, size: 34).foregroundStyle(Look.tertiary)
            Text("No downloads").monoLabel(11).foregroundStyle(Look.secondary)
            Text("Files you download from websites land here, and in Files under On My iPhone › Peek.")
                .font(.system(size: 13)).foregroundStyle(Look.tertiary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 70)
        .transition(.blurFade)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).monoLabel(10).foregroundStyle(Look.secondary).padding(.leading, 14)
            VStack(spacing: 0) {
                Group(subviews: content()) { rows in
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        row
                        if i < rows.count - 1 {
                            Rectangle().fill(Look.hairline).frame(height: 0.5).padding(.leading, 56)
                        }
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Look.card))
        }
        .transition(.blurRise)
    }

    private func activeRow(_ item: Downloads.Active) -> some View {
        HStack(spacing: 12) {
            ProgressRing(fraction: item.fraction).frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.name).font(.system(size: 15, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule().fill(.white).frame(width: g.size.width * max(0.03, item.fraction ?? 0.03))
                            .animation(.easeOut(duration: 0.3), value: item.fraction)
                    }
                }
                .frame(height: 3)
                Text(sizeText(item)).font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Look.tertiary)
                    .contentTransition(.numericText())
            }
            Button { downloads.cancel(item) } label: {
                PeekIcon(.close, size: 13).foregroundStyle(Look.secondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .accessibilityLabel("Cancel \(item.name)")
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
    }

    private func fileRow(_ file: Downloads.File) -> some View {
        Button { preview = file.url } label: {
            HStack(spacing: 12) {
                FileTile(url: file.url)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name).font(.system(size: 15, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                    Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                        .font(.system(size: 12.5)).foregroundStyle(Look.secondary)
                }
                Spacer(minLength: 6)
                Text(file.date.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced)).foregroundStyle(Look.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { preview = file.url } label: { Label("Open", systemImage: "eye") }
            ShareLink(item: file.url) { Label("Share", systemImage: "square.and.arrow.up") }
            Button(role: .destructive) {
                withAnimation(Motion.snappy) { downloads.delete(file) }
            } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func sizeText(_ item: Downloads.Active) -> String {
        let got = ByteCountFormatter.string(fromByteCount: item.received, countStyle: .file)
        guard item.expected > 0 else { return got }
        let total = ByteCountFormatter.string(fromByteCount: item.expected, countStyle: .file)
        return "\(got) of \(total)"
    }
}

/// A ring that fills as a download comes in; it spins while the size isn't known.
private struct ProgressRing: View {
    let fraction: Double?
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.15), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: fraction ?? 0.25)
                .stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(fraction == nil ? (spin ? 270 : -90) : -90))
                .animation(fraction == nil ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .easeOut(duration: 0.3),
                           value: fraction == nil ? spin : false)
                .animation(.easeOut(duration: 0.3), value: fraction)
            PeekIcon(.arrowUp, size: 13).rotationEffect(.degrees(180)).foregroundStyle(.white)
        }
        .onAppear { spin = true }
    }
}

/// The file's type as a small tile: its extension, set like Peek's labels.
private struct FileTile: View {
    let url: URL

    var body: some View {
        let ext = url.pathExtension.uppercased()
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.white.opacity(0.08))
            .frame(width: 32, height: 32)
            .overlay {
                if ext.isEmpty {
                    PeekIcon(.download, size: 16).foregroundStyle(.white.opacity(0.8))
                } else {
                    Text(String(ext.prefix(4))).font(.system(size: ext.count > 3 ? 8.5 : 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
    }
}
