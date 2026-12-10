import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PeekWidgets: WidgetBundle {
    var body: some Widget {
        DownloadLiveActivity()
    }
}

/// Downloads in progress, in Peek's look: black, a metal-white progress line, mono labels.
struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .activityBackgroundTint(.black)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Glyph(state: state, size: 40).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(state.percentText).font(.system(size: 17, weight: .bold, design: .monospaced))
                        .contentTransition(.numericText())
                        .foregroundStyle(.white).padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.title).font(.system(size: 10, weight: .medium, design: .monospaced))
                            .textCase(.uppercase).foregroundStyle(.white.opacity(0.55))
                        Text(state.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        ProgressLine(fraction: state.fraction, phase: state.phase)
                        HStack {
                            Text(state.sizeText)
                            Spacer()
                            if state.count > 1 { Text("\(state.count) files") }
                        }
                        .font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.5))
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: state.phase == .downloading ? "arrow.down" : state.phase == .done ? "checkmark" : "xmark")
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            } compactTrailing: {
                Text(state.percentText).font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .contentTransition(.numericText()).foregroundStyle(.white)
            } minimal: {
                Glyph(state: state, size: 22)
            }
            .keylineTint(.white)
        }
    }
}

private struct LockScreenView: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 14) {
            Glyph(state: state, size: 46)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Peek · \(state.title)").font(.system(size: 11, weight: .medium, design: .monospaced))
                        .textCase(.uppercase).foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    Text(state.percentText).font(.system(size: 13, weight: .bold, design: .monospaced))
                        .contentTransition(.numericText()).foregroundStyle(.white)
                }
                Text(state.name).font(.system(size: 16, weight: .semibold)).lineLimit(1).foregroundStyle(.white)
                ProgressLine(fraction: state.fraction, phase: state.phase)
                if !state.sizeText.isEmpty {
                    Text(state.sizeText).font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
        }
        .padding(16)
    }
}

/// A ring around the download arrow, filling as it comes in.
private struct Glyph: View {
    let state: DownloadActivityAttributes.ContentState
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.18), lineWidth: size * 0.08)
            Circle()
                .trim(from: 0, to: state.phase == .downloading ? (state.fraction ?? 0.08) : 1)
                .stroke(state.phase == .failed ? Color(red: 1, green: 0.42, blue: 0.38) : .white,
                        style: StrokeStyle(lineWidth: size * 0.08, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: state.phase == .downloading ? "arrow.down" : state.phase == .done ? "checkmark" : "xmark")
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

private struct ProgressLine: View {
    let fraction: Double?
    let phase: DownloadActivityAttributes.ContentState.Phase

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15))
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(0.55), .white], startPoint: .leading, endPoint: .trailing))
                    .frame(width: g.size.width * (phase == .downloading ? max(0.04, fraction ?? 0.04) : 1))
            }
        }
        .frame(height: 4)
    }
}

extension DownloadActivityAttributes.ContentState {
    var title: String {
        switch phase {
        case .downloading: count > 1 ? "Downloading \(count)" : "Downloading"
        case .done: "Downloaded"
        case .failed: "Download failed"
        }
    }

    var percentText: String {
        switch phase {
        case .done: return "Done"
        case .failed: return "—"
        case .downloading: return fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "…"
        }
    }

    var sizeText: String {
        guard phase == .downloading, received > 0 else { return "" }
        let style = ByteCountFormatter.CountStyle.file
        let got = ByteCountFormatter.string(fromByteCount: received, countStyle: style)
        guard expected > 0 else { return got }
        return "\(got) of \(ByteCountFormatter.string(fromByteCount: expected, countStyle: style))"
    }
}
