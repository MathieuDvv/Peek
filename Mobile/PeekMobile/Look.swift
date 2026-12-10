import SwiftUI
import UIKit

/// Peek's look, taken from the Mac app (Look.swift, Chrome in TabStripView.swift): sans for content, tiny
/// uppercase mono for labels, heavy condensed display type, black controls with a flowing chrome rim, and
/// the page shown as a rounded card inside a frame that takes the site's color.
enum Look {
    /// Chrome.card (dark): grouped panels.
    static let card = Color(red: 0.15, green: 0.15, blue: 0.16)
    /// Chrome.frame (dark).
    static let frame = Color(red: 0.11, green: 0.11, blue: 0.12)
    /// The frame when a site gives no color: Chrome.card (light), so the white page still reads as a card.
    static let noColorFrame = UIColor(red: 0.953, green: 0.957, blue: 0.965, alpha: 1)
    static let hairline = Color.white.opacity(0.08)
    static let secondary = Color.white.opacity(0.55)
    static let tertiary = Color.white.opacity(0.35)
    static let live = Color(red: 0.19, green: 0.82, blue: 0.35)

    /// Radius of the page card; the screen's own corners are much rounder, so this sits well inside them.
    static let pageRadius: CGFloat = 16

    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy).width(.condensed) }
}

extension View {
    /// Look.label on the Mac: uppercase mono, medium, tracking 8% of the size.
    func monoLabel(_ size: CGFloat = 10.5) -> some View {
        font(.system(size: size, weight: .medium, design: .monospaced)).kerning(size * 0.08).textCase(.uppercase)
    }
}

// MARK: - Liquid metal

/// The Mac's MetallicRim, approximated: bright and dark chrome bands, with faint red and blue fringes,
/// slowly flowing around a shape's edge.
struct MetalRim<S: InsettableShape>: View {
    let shape: S
    var width: CGFloat = 1.5
    var speed: Double = 1
    var intensity: Double = 1

    private static var stops: [Gradient.Stop] {
        [
            .init(color: .white, location: 0),
            .init(color: Color(white: 0.35), location: 0.12),
            .init(color: Color(red: 1, green: 0.78, blue: 0.78), location: 0.2),
            .init(color: .white, location: 0.27),
            .init(color: Color(white: 0.25), location: 0.42),
            .init(color: Color(white: 0.85), location: 0.55),
            .init(color: Color(red: 0.72, green: 0.82, blue: 1), location: 0.63),
            .init(color: Color(white: 0.3), location: 0.78),
            .init(color: Color(white: 0.9), location: 0.9),
            .init(color: .white, location: 1),
        ]
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: speed == 0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate * 24 * speed
            shape.strokeBorder(AngularGradient(stops: Self.stops, center: .center, angle: .degrees(t.truncatingRemainder(dividingBy: 360))),
                               lineWidth: width)
                .opacity(intensity)
        }
        .allowsHitTesting(false)
    }
}

/// A black round control with a liquid metal rim (the Mac's MetallicButton).
struct MetalButton<Label: View>: View {
    var size: CGFloat = 34
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(.black)
                MetalRim(shape: Circle(), width: 1.5)
                label.foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
    }
}

/// A black capsule with a metal rim, for the one main action in a view.
struct MetalCapsule<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            label
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(Capsule().fill(.black))
                .overlay(MetalRim(shape: Capsule(), width: 1.5))
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(duration: 0.25), value: configuration.isPressed)
    }
}

struct LiveDot: View {
    var on = true
    var body: some View {
        Circle().fill(on ? Look.live : Color.gray.opacity(0.6)).frame(width: 6, height: 6)
    }
}

/// The new tab page's background: a soft charcoal middle sinking to true black at the edges.
struct Vignette: View {
    var body: some View {
        GeometryReader { g in
            RadialGradient(stops: [.init(color: Color(white: 0.13), location: 0),
                                   .init(color: Color(white: 0.13), location: 0.3),
                                   .init(color: .black, location: 1)],
                           center: UnitPoint(x: 0.5, y: 0.42), startRadius: 0,
                           endRadius: hypot(g.size.width * 0.62, g.size.height * 0.7))
        }
        .background(.black)
    }
}

// MARK: - Colors

extension UIColor {
    /// Parses what pages put in theme-color and computed styles: "#rgb", "#rrggbb", "rgb(…)", "rgba(…)".
    static func css(_ raw: String) -> UIColor? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if s.hasPrefix("#") {
            var hex = String(s.dropFirst())
            if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
            let shift: UInt64 = hex.count == 8 ? 8 : 0
            let alpha = hex.count == 8 ? CGFloat(v & 0xff) / 255 : 1
            guard alpha > 0.5 else { return nil }
            return UIColor(red: CGFloat((v >> (16 + shift)) & 0xff) / 255, green: CGFloat((v >> (8 + shift)) & 0xff) / 255,
                           blue: CGFloat((v >> shift) & 0xff) / 255, alpha: 1)
        }
        guard let open = s.firstIndex(of: "("), let close = s.lastIndex(of: ")") else { return nil }
        let parts = s[s.index(after: open)..<close]
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 3, (parts.count < 4 || parts[3] > 0.5) else { return nil }
        return UIColor(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
    }

    private var luminance: CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        func lin(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// White text reads better than black below this luminance (the WCAG contrast crossover).
    var isDark: Bool { luminance < 0.179 }

    /// Text that sits on this color.
    var ink: Color { isDark ? .white : Color(white: 0.07) }
}

extension URL {
    /// "https://www.news.ycombinator.com/item" → "news.ycombinator.com".
    var displayHost: String {
        guard var h = host?.lowercased() else { return absoluteString }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    /// Same page, ignoring the fragment and the mobile subdomain a site may redirect the phone to.
    func samePage(as other: URL?) -> Bool {
        guard let other else { return false }
        func key(_ u: URL) -> String {
            var h = u.host?.lowercased() ?? ""
            for p in ["www.", "m.", "mobile."] where h.hasPrefix(p) { h.removeFirst(p.count) }
            h = h.replacingOccurrences(of: ".m.", with: ".")
            return h + u.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + (u.query ?? "")
        }
        return key(self) == key(other)
    }
}


/// The fixed top row used by Tabs and Settings.
struct PeekScreenHeader<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            leading
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

struct PeekSectionPicker<Item: Hashable>: View {
    let items: [Item]
    let selection: Item
    let title: (Item) -> String
    let icon: (Item) -> HugeIcon
    var compact = true
    /// Three or more pages in the wide style: only the selected one spells out its name.
    var iconOnlyUnselected = false
    let select: (Item) -> Void
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.self) { item in
                let selected = item == selection
                Button {
                    withAnimation(Motion.snappy) { select(item) }
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    Group {
                        if compact {
                            // Icons only: the page's own title says where you are.
                            PeekIcon(icon(item), size: 18, stroke: 1.7)
                                .frame(width: 48, height: 38)
                        } else {
                            HStack(spacing: 0) {
                                PeekIcon(icon(item), size: 16, stroke: 1.7)
                                    .frame(width: 34, height: 36)
                                if selected || !iconOnlyUnselected {
                                    Text(title(item))
                                        .font(.system(size: 14, weight: .semibold))
                                        .lineLimit(1)
                                        .fixedSize()
                                        .padding(.trailing, 12)
                                        .transition(.blurFade)
                                }
                            }
                        }
                    }
                    .foregroundStyle(selected ? .white : Look.secondary)
                    .background {
                        if selected {
                            Capsule().fill(.black)
                                .overlay(MetalRim(shape: Capsule(), width: 1.5))
                                .matchedGeometryEffect(id: "selection", in: thumb)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(item))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(.black))
        .overlay(Capsule().strokeBorder(Look.hairline))
    }
}

// MARK: - Motion

/// One set of springs for the whole app, so every move feels like it comes from the same hand: quick to
/// start, settling without a wobble you'd notice.
enum Motion {
    /// The notch turning into the command bar and back, tabs opening: the big shape changes.
    static let morph = Animation.spring(response: 0.46, dampingFraction: 0.84)
    /// Selections, toggles, small things snapping into place.
    static let snappy = Animation.spring(response: 0.3, dampingFraction: 0.86)
    /// The notch narrowing to a pill and back.
    static let notch = Animation.spring(response: 0.42, dampingFraction: 0.8)
    /// Content fading through, behind a shape that's moving.
    static let fade = Animation.easeOut(duration: 0.18)
}

/// Fades with a soft blur and a slight scale, so content dissolves into a moving shape instead of popping.
private struct BlurFade: ViewModifier {
    let amount: CGFloat
    func body(content: Content) -> some View {
        content
            .blur(radius: amount * 8)
            .opacity(1 - amount)
            .scaleEffect(1 - amount * 0.06)
    }
}

extension AnyTransition {
    static var blurFade: AnyTransition {
        .modifier(active: BlurFade(amount: 1), identity: BlurFade(amount: 0))
    }

    /// Rises a little while it blurs in; sinks back while it blurs out.
    static var blurRise: AnyTransition {
        .modifier(active: BlurFade(amount: 1), identity: BlurFade(amount: 0)).combined(with: .offset(y: 10))
    }
}
