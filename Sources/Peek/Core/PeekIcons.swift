import Foundation

/// Peek's icon set (Peek Legacy keeps Hugeicons). Same 24pt grid and names as HugeIcon, so every call site keeps working.
/// Still rounded (round caps and joins), but drawn from straight lines and small-radius corners instead of
/// soft organic curves, with a few Y2K touches: four-point glints, a lens highlight, a hex-nut gear.
enum PeekIcons {
    private static let attrs = ##"stroke="#000" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.5" fill="none""##

    private static func p(_ ds: String...) -> String {
        ds.map { "<path d=\"\($0)\" \(attrs)/>" }.joined()
    }

    private static func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double = 2) -> String {
        "<rect x=\"\(x)\" y=\"\(y)\" width=\"\(w)\" height=\"\(h)\" rx=\"\(r)\" \(attrs)/>"
    }

    private static func circle(_ cx: Double, _ cy: Double, _ r: Double) -> String {
        "<circle cx=\"\(cx)\" cy=\"\(cy)\" r=\"\(r)\" \(attrs)/>"
    }

    private static func dot(_ cx: Double, _ cy: Double, _ r: Double = 0.9) -> String {
        "<circle cx=\"\(cx)\" cy=\"\(cy)\" r=\"\(r)\" fill=\"#000\"/>"
    }

    /// A filled four-point star with concave sides: the Y2K glint.
    private static func glint(_ cx: Double, _ cy: Double, _ r: Double) -> String {
        let k = r * 0.18
        let d = "M\(cx) \(cy - r)Q\(cx + k) \(cy - k) \(cx + r) \(cy)Q\(cx + k) \(cy + k) \(cx) \(cy + r)"
            + "Q\(cx - k) \(cy + k) \(cx - r) \(cy)Q\(cx - k) \(cy - k) \(cx) \(cy - r)Z"
        return "<path d=\"\(d)\" fill=\"#000\"/>"
    }

    private static let bubble = "M4 5.5H20V16.5H11L6.5 20V16.5H4Z"
    private static let speaker = "M4 9.5H7.5L12 5.5V18.5L7.5 14.5H4Z"
    private static let shield = "M12 3L19.5 5.5V11.5C19.5 16 16.3 19.4 12 21C7.7 19.4 4.5 16 4.5 11.5V5.5Z"

    static func body(for icon: HugeIcon) -> String {
        switch icon {
        case .back: p("M15 5.5L8.5 12L15 18.5")
        case .forward: p("M9 5.5L15.5 12L9 18.5")
        case .chevronDown: p("M6.5 9.5L12 15L17.5 9.5")
        case .chevronUp: p("M6.5 14.5L12 9L17.5 14.5")
        case .arrowUp: p("M12 19V5.5", "M6.5 11L12 5.5L17.5 11")
        case .arrowUpRight: p("M7 17L17 7", "M9 7H17V15")
        case .reload: p("M19.5 12A7.5 7.5 0 1 1 17.3 6.7", "M19.5 3.5V7.5H15.5")
        case .close: p("M6 6L18 18", "M18 6L6 18")
        case .add: p("M12 5V19", "M5 12H19")
        case .download: p("M8.5 4H6A2.5 2.5 0 0 0 3.5 6.5V17.5A2.5 2.5 0 0 0 6 20H18A2.5 2.5 0 0 0 20.5 17.5V6.5A2.5 2.5 0 0 0 18 4H15.5", "M12 2.5V13.5", "M8.5 10L12 13.5L15.5 10")
        case .shieldOn: p(shield, "M8.8 12.2L11 14.4L15.2 10")
        case .shieldOff: p(shield, "M4 4L20 20")
        case .pipEnter: rect(3, 5, 18, 14, 2.5) + rect(12.5, 12, 5.5, 4, 1) + p("M7 8.5L10 11.5", "M10 8.5V11.5H7")
        case .pipExit: rect(3, 5, 18, 14, 2.5) + rect(12.5, 12, 5.5, 4, 1) + p("M10 11.5L7 8.5", "M7 11.5V8.5H10")
        case .puzzle: p("M5 7.5H9V6.5A2 2 0 0 1 13 6.5V7.5H17V11.5H18A2 2 0 0 1 18 15.5H17V19.5H5Z")
        case .chat: p(bubble)
        case .newChat: p("M12 5.5H4V16.5H6.5V20L11 16.5H20V11.5", "M17.5 2.5V8.5", "M14.5 5.5H20.5")
        case .chatQuestion: p(bubble, "M10 9.2A2 2 0 1 1 12.6 11.1C12.1 11.4 12 11.8 12 12.3") + dot(12, 14.4)
        case .split: rect(3.5, 5, 17, 14, 2.5) + p("M12 5V19")
        case .floatPanel: rect(2.5, 5.5, 12, 13, 2.5) + rect(16.5, 3.5, 5, 17, 2) + glint(19, 12, 1.7)
        case .globe: circle(12, 12.5, 8) + p("M4 12.5H20", "M12 4.5C14.8 7 14.8 18 12 20.5C9.2 18 9.2 7 12 4.5") + glint(20, 4, 2.6)
        case .search: circle(10.5, 10.5, 6.5) + p("M15.5 15.5L20.5 20.5", "M7.6 9.6A3 3 0 0 1 9.6 7.6")
        case .stop: rect(6.5, 6.5, 11, 11, 2)
        case .square: rect(4.5, 4.5, 15, 15, 2.5)
        case .cancelCircle: circle(12, 12, 8.5) + p("M9 9L15 15", "M15 9L9 15")
        case .clock: circle(12, 12, 8.5) + p("M12 7.5V12L15 14")
        case .folder: p("M3.5 5.5H9.5L11.5 8H20.5V18.5H3.5Z", "M3.5 11H20.5")
        case .sparkles: p("M10.5 3C10.5 8 12 9.8 17 10.5C12 11.2 10.5 13 10.5 18C10.5 13 9 11.2 4 10.5C9 9.8 10.5 8 10.5 3Z") + glint(18.5, 18, 2.8)
        case .link: p("M9 15L15 9", "M7.5 11.5L4.8 14.2A3.7 3.7 0 0 0 9.8 19.2L12.5 16.5", "M16.5 12.5L19.2 9.8A3.7 3.7 0 0 0 14.2 4.8L11.5 7.5")
        case .settings: p("M12 3L19.8 7.5V16.5L12 21L4.2 16.5V7.5Z") + circle(12, 12, 3)
        case .tab: p("M3.5 8.5H20.5V19H3.5Z", "M3.5 8.5V5H11.5V8.5")
        case .delete: p("M4.5 6.5H19.5", "M9.5 6.5V4H14.5V6.5", "M6.5 6.5L7.5 20H16.5L17.5 6.5", "M10 10.5V16", "M14 10.5V16")
        case .volume: p(speaker, "M15.5 9.5C16.5 10.8 16.5 13.2 15.5 14.5", "M18.5 7C20.5 9.5 20.5 14.5 18.5 17")
        case .volumeOff: p(speaker, "M16 9.5L21 14.5", "M21 9.5L16 14.5")
        case .reader: p("M12 6.5C10 5 7 4.5 3.5 5V18.5C7 18 10 18.5 12 20C14 18.5 17 18 20.5 18.5V5C17 4.5 14 5 12 6.5Z", "M12 6.5V20")
        case .incognito: p("M2.5 11H21.5", "M5.5 11L7.5 4.5H16.5L18.5 11", "M10.5 16.5C11.5 15.8 12.5 15.8 13.5 16.5") + circle(7.5, 17, 3) + circle(16.5, 17, 3)
        case .spaces: p("M12 3.5L20.5 8L12 12.5L3.5 8Z", "M3.5 12L12 16.5L20.5 12", "M3.5 16L12 20.5L20.5 16")
        case .agents: rect(3, 4.5, 18, 15, 2.5) + p("M7 10L10 12.5L7 15", "M12.5 15H17")
        case .inspect: p("M8 7L3.5 12L8 17", "M16 7L20.5 12L16 17", "M13.5 5L10.5 19") + glint(19.5, 4.5, 2)
        case .phone: rect(6.5, 2.5, 11, 19, 2.5) + p("M10.5 5.5H13.5")
        case .rotate: rect(4, 10, 16, 9.5, 2) + p("M8.5 6H15A3.5 3.5 0 0 1 18.5 9.5", "M10.5 4L8.5 6L10.5 8")
        case .contrast: circle(12, 12, 8) + "<path d=\"M12 4V20A8 8 0 0 0 12 4Z\" fill=\"#000\"/>"
        case .camera: p("M3.5 7.5H7.5L9 5H15L16.5 7.5H20.5V19H3.5Z") + circle(12, 13, 3.5) + dot(17.6, 10.2, 0.8)
        case .ticket: p("M3 6H21V10A2 2 0 0 0 21 14V18H3V14A2 2 0 0 0 3 10Z", "M9.5 6.5V7.5", "M9.5 11V13", "M9.5 16.5V17.5") + glint(15.5, 12, 2.4)
        }
    }
}
