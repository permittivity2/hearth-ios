import SwiftUI
import HearthChatKit

/// The 24 animals of the passcode grid, drawn from the same vector data as the web client's tiles
/// (`App/Resources/Chat/animals.json`, made from hearth's `contrib/chat-web/src/animals.js`: circles, ellipses, rects
/// and SVG paths on a 64 x 64 board, each animal on its own ground colour). The look-alikes carry an object of their
/// own besides their colour: the gerbil a sunflower seed, the hamster its wheel, the marmot a rock under a mountain, the
/// raccoon its mask and ringed tail, the badger a shovel, the black bear a honey pot; the butterfly has blue wings.
/// No image files, nothing fetched.
enum AnimalArt {
    struct Part: Decodable {
        var tag: String
        var cx: Double?, cy: Double?, r: Double?, rx: Double?, ry: Double?
        var x: Double?, y: Double?, width: Double?, height: Double?
        var d: String?
        var fill: String?
        var stroke: String?
        var strokeWidth: Double?
        var transform: String?
        enum CodingKeys: String, CodingKey {
            case tag, cx, cy, r, rx, ry, x, y, width, height, d, fill, stroke, transform
            case strokeWidth = "stroke-width"
        }
    }
    struct Animal: Decodable { var name: String; var bg: String; var parts: [Part] }

    static let all: [String: Animal] = {
        guard let url = Bundle.main.url(forResource: "animals", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Animal].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: list.map { ($0.name, $0) })
    }()

    static func color(_ s: String?) -> Color? {
        guard var h = s, h.hasPrefix("#") else { return nil }
        h.removeFirst()
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        return Color(hex: "#" + h)
    }

    /// `rotate(a cx cy)` as a transform.
    static func rotation(_ t: String?) -> CGAffineTransform {
        guard let t, t.hasPrefix("rotate(") else { return .identity }
        let n = t.dropFirst(7).dropLast().split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
        guard let a = n.first else { return .identity }
        let cx = n.count > 2 ? n[1] : 0, cy = n.count > 2 ? n[2] : 0
        return CGAffineTransform(translationX: cx, y: cy).rotated(by: a * .pi / 180).translatedBy(x: -cx, y: -cy)
    }

    static func path(_ p: Part) -> Path {
        var path: Path
        switch p.tag {
        case "circle":
            let r = p.r ?? 0
            path = Path(ellipseIn: CGRect(x: (p.cx ?? 0) - r, y: (p.cy ?? 0) - r, width: 2 * r, height: 2 * r))
        case "ellipse":
            let rx = p.rx ?? 0, ry = p.ry ?? 0
            path = Path(ellipseIn: CGRect(x: (p.cx ?? 0) - rx, y: (p.cy ?? 0) - ry, width: 2 * rx, height: 2 * ry))
        case "rect":
            let rect = CGRect(x: p.x ?? 0, y: p.y ?? 0, width: p.width ?? 0, height: p.height ?? 0)
            path = (p.rx ?? 0) > 0 ? Path(roundedRect: rect, cornerRadius: p.rx ?? 0) : Path(rect)
        default:
            path = SVGPath.parse(p.d ?? "")
        }
        let t = rotation(p.transform)
        return t.isIdentity ? path : path.applying(t)
    }
}

/// A small reader of SVG path data: M L H V C S Q T Z, absolute and relative (what the animals use).
enum SVGPath {
    static func parse(_ d: String) -> Path {
        var tokens: [String] = []
        var num = ""
        func flush() { if !num.isEmpty { tokens.append(num); num = "" } }
        for ch in d {
            if ch.isLetter && ch != "e" && ch != "E" { flush(); tokens.append(String(ch)) }
            else if ch == "-" { if num.last == "e" || num.last == "E" { num.append(ch) } else { flush(); num = "-" } }
            else if ch == " " || ch == "," || ch == "\n" { flush() }
            else if ch == "." && num.contains(".") { flush(); num = "." }
            else { num.append(ch) }
        }
        flush()
        var path = Path()
        var i = 0
        var cmd: Character = "M"
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastCtrl: CGPoint?
        var lastQ: CGPoint?
        func n() -> Double? {
            guard i < tokens.count, let v = Double(tokens[i]) else { return nil }
            i += 1; return v
        }
        while i < tokens.count {
            if let c = tokens[i].first, c.isLetter { cmd = c; i += 1 }
            let rel = cmd.isLowercase
            let o = rel ? cur : .zero
            switch cmd.uppercased().first! {
            case "M":
                guard let x = n(), let y = n() else { i = tokens.count; break }
                cur = CGPoint(x: o.x + x, y: o.y + y); start = cur
                path.move(to: cur)
                cmd = rel ? "l" : "L"
                lastCtrl = nil; lastQ = nil
            case "L":
                guard let x = n(), let y = n() else { i = tokens.count; break }
                cur = CGPoint(x: o.x + x, y: o.y + y); path.addLine(to: cur); lastCtrl = nil; lastQ = nil
            case "H":
                guard let x = n() else { i = tokens.count; break }
                cur = CGPoint(x: (rel ? cur.x : 0) + x, y: cur.y); path.addLine(to: cur); lastCtrl = nil; lastQ = nil
            case "V":
                guard let y = n() else { i = tokens.count; break }
                cur = CGPoint(x: cur.x, y: (rel ? cur.y : 0) + y); path.addLine(to: cur); lastCtrl = nil; lastQ = nil
            case "C":
                guard let x1 = n(), let y1 = n(), let x2 = n(), let y2 = n(), let x = n(), let y = n() else { i = tokens.count; break }
                let c2 = CGPoint(x: o.x + x2, y: o.y + y2)
                let end = CGPoint(x: o.x + x, y: o.y + y)
                path.addCurve(to: end, control1: CGPoint(x: o.x + x1, y: o.y + y1), control2: c2)
                cur = end; lastCtrl = c2; lastQ = nil
            case "S":
                guard let x2 = n(), let y2 = n(), let x = n(), let y = n() else { i = tokens.count; break }
                let c1 = lastCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                let c2 = CGPoint(x: o.x + x2, y: o.y + y2)
                let end = CGPoint(x: o.x + x, y: o.y + y)
                path.addCurve(to: end, control1: c1, control2: c2)
                cur = end; lastCtrl = c2; lastQ = nil
            case "Q":
                guard let x1 = n(), let y1 = n(), let x = n(), let y = n() else { i = tokens.count; break }
                let c = CGPoint(x: o.x + x1, y: o.y + y1)
                let end = CGPoint(x: o.x + x, y: o.y + y)
                path.addQuadCurve(to: end, control: c)
                cur = end; lastQ = c; lastCtrl = nil
            case "T":
                guard let x = n(), let y = n() else { i = tokens.count; break }
                let c = lastQ.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                let end = CGPoint(x: o.x + x, y: o.y + y)
                path.addQuadCurve(to: end, control: c)
                cur = end; lastQ = c; lastCtrl = nil
            case "Z":
                path.closeSubpath(); cur = start; lastCtrl = nil; lastQ = nil
                if i < tokens.count, let c = tokens[i].first, !c.isLetter { cmd = "L" }
            default:
                i += 1
            }
        }
        return path
    }
}

/// One animal on its ground (64 x 64 scaled to `size`); the tile's label names it, so the drawing is hidden from
/// VoiceOver.
struct AnimalIcon: View {
    let name: String
    var size: CGFloat = 56
    var body: some View {
        Canvas { ctx, sz in
            guard let a = AnimalArt.all[name] else { return }
            let s = sz.width / 64
            ctx.scaleBy(x: s, y: s)
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: 64, height: 64), cornerRadius: 6), with: .color(AnimalArt.color(a.bg) ?? .gray))
            for p in a.parts {
                let path = AnimalArt.path(p)
                if let f = AnimalArt.color(p.fill) { ctx.fill(path, with: .color(f)) }
                else if p.fill == nil && p.stroke == nil { ctx.fill(path, with: .color(.black)) }
                if let st = AnimalArt.color(p.stroke) {
                    ctx.stroke(path, with: .color(st), style: StrokeStyle(lineWidth: p.strokeWidth ?? 1, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
