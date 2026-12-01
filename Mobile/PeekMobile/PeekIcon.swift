import SwiftUI

/// Peek's own icons on the phone, drawn from the same SVG source as the Mac (PeekIcons.swift): rounded caps
/// and joins on a 24pt grid, tinted by the foreground style.
struct PeekIcon: View {
    let icon: HugeIcon
    var size: CGFloat = 18
    /// Hugeicons' default is 1.5 on the 24pt grid, as on the Mac.
    var stroke: CGFloat = 1.6

    init(_ icon: HugeIcon, size: CGFloat = 18, stroke: CGFloat = 1.6) {
        self.icon = icon
        self.size = size
        self.stroke = stroke
    }

    var body: some View {
        Canvas { ctx, canvas in
            let scale = canvas.width / 24
            ctx.scaleBy(x: scale, y: scale)
            for shape in IconShapes.shapes(for: icon) {
                if shape.filled {
                    ctx.fill(shape.path, with: .foreground)
                } else {
                    ctx.stroke(shape.path, with: .foreground,
                               style: StrokeStyle(lineWidth: stroke, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Turns an icon's SVG body into paths. Covers what Peek's icons use: <path d> (M L H V Q C A Z, absolute
/// and relative), <rect rx>, and <circle>; an element with fill="#000" is filled, the rest are stroked.
enum IconShapes {
    struct Shape { let path: Path; let filled: Bool }

    private static var cache: [HugeIcon: [Shape]] = [:]

    static func shapes(for icon: HugeIcon) -> [Shape] {
        if let cached = cache[icon] { return cached }
        let shapes = parse(PeekIcons.body(for: icon))
        cache[icon] = shapes
        return shapes
    }

    private static func parse(_ svg: String) -> [Shape] {
        var shapes: [Shape] = []
        var rest = Substring(svg)
        while let open = rest.firstIndex(of: "<") {
            guard let close = rest[open...].firstIndex(of: ">") else { break }
            let tag = rest[rest.index(after: open)..<close]
            rest = rest[rest.index(after: close)...]
            let name = tag.prefix { $0.isLetter }
            let a = attributes(String(tag))
            let filled = a["fill"].map { $0 != "none" } ?? false
            var path = Path()
            switch name {
            case "path":
                path = pathData(a["d"] ?? "")
            case "rect":
                let r = CGRect(x: num(a["x"]), y: num(a["y"]), width: num(a["width"]), height: num(a["height"]))
                let rx = num(a["rx"])
                path = Path(roundedRect: r, cornerSize: CGSize(width: rx, height: rx))
            case "circle":
                let r = num(a["r"])
                path = Path(ellipseIn: CGRect(x: num(a["cx"]) - r, y: num(a["cy"]) - r, width: r * 2, height: r * 2))
            default:
                continue
            }
            shapes.append(Shape(path: path, filled: filled))
        }
        return shapes
    }

    private static func num(_ s: String?) -> CGFloat { CGFloat(Double(s ?? "") ?? 0) }

    private static func attributes(_ tag: String) -> [String: String] {
        var out: [String: String] = [:]
        var s = Substring(tag)
        while let eq = s.firstIndex(of: "=") {
            let key = s[..<eq].split(separator: " ").last.map(String.init) ?? ""
            guard let q1 = s[eq...].firstIndex(of: "\""),
                  let q2 = s[s.index(after: q1)...].firstIndex(of: "\"") else { break }
            out[key] = String(s[s.index(after: q1)..<q2])
            s = s[s.index(after: q2)...]
        }
        return out
    }

    /// SVG path data → Path.
    private static func pathData(_ d: String) -> Path {
        var tokens: [String] = []
        var current = ""
        func flush() { if !current.isEmpty { tokens.append(current); current = "" } }
        for ch in d {
            if ch.isLetter && ch != "e" { flush(); tokens.append(String(ch)) }
            else if ch == " " || ch == "," { flush() }
            else if ch == "-" && !current.isEmpty && !current.hasSuffix("e") { flush(); current = "-" }
            else if ch == "." && current.contains(".") { flush(); current = "." }
            else { current.append(ch) }
        }
        flush()

        var path = Path()
        var i = 0
        var command: Character = "M"
        var point = CGPoint.zero, start = CGPoint.zero
        func next() -> CGFloat {
            defer { i += 1 }
            return i < tokens.count ? CGFloat(Double(tokens[i]) ?? 0) : 0
        }
        while i < tokens.count {
            if let c = tokens[i].first, c.isLetter { command = c; i += 1 }
            let rel = command.isLowercase
            func pt() -> CGPoint {
                let x = next(), y = next()
                return rel ? CGPoint(x: point.x + x, y: point.y + y) : CGPoint(x: x, y: y)
            }
            switch command.uppercased() {
            case "M":
                point = pt(); start = point; path.move(to: point)
                command = rel ? "l" : "L"
            case "L":
                point = pt(); path.addLine(to: point)
            case "H":
                let x = next(); point.x = rel ? point.x + x : x; path.addLine(to: point)
            case "V":
                let y = next(); point.y = rel ? point.y + y : y; path.addLine(to: point)
            case "Q":
                let c = pt(), p = pt(); path.addQuadCurve(to: p, control: c); point = p
            case "C":
                let c1 = pt(), c2 = pt(), p = pt(); path.addCurve(to: p, control1: c1, control2: c2); point = p
            case "A":
                let rx = next(), ry = next()
                _ = next()
                let large = next() != 0, sweep = next() != 0
                let p = pt()
                arc(&path, from: point, to: p, radius: (rx + ry) / 2, large: large, sweep: sweep)
                point = p
            case "Z":
                path.closeSubpath(); point = start
            default:
                i += 1
            }
        }
        return path
    }

    /// An SVG arc (circular: Peek's icons never rotate or squash one) from its end points.
    private static func arc(_ path: inout Path, from p0: CGPoint, to p1: CGPoint, radius: CGFloat, large: Bool, sweep: Bool) {
        let dx = (p1.x - p0.x) / 2, dy = (p1.y - p0.y) / 2
        let half = hypot(dx, dy)
        guard half > 0 else { return }
        let r = max(radius, half)
        let h = sqrt(max(0, r * r - half * half))
        // The centre sits on the perpendicular bisector; which side depends on the two flags.
        let sign: CGFloat = large == sweep ? -1 : 1
        let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
        let center = CGPoint(x: mid.x + sign * h * (-dy / half), y: mid.y + sign * h * (dx / half))
        let a0 = atan2(p0.y - center.y, p0.x - center.x)
        let a1 = atan2(p1.y - center.y, p1.x - center.x)
        // SVG's sweep flag 1 runs in the positive angle direction; in a y-down space that is clockwise on
        // screen, which Path calls clockwise: false.
        path.addArc(center: center, radius: r, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: !sweep)
    }
}
