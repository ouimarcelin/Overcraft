// SVGWriter.swift: turns the objects VectorCraft hands a filter plug-in into SVG.
// Used only when VectorCraft runs without its control port; otherwise
// VectorCraft's own SVG exporter is used.
import Foundation

enum SVGWriter {
    static func svg(objects: [[String: Any]]) -> String {
        var minX = Double.infinity, minY = Double.infinity
        var maxX = -Double.infinity, maxY = -Double.infinity
        for o in objects {
            if let b = o["bounds"] as? [Any], b.count == 4,
               let x0 = Bridge.num(b[0]), let y0 = Bridge.num(b[1]),
               let x1 = Bridge.num(b[2]), let y1 = Bridge.num(b[3]) {
                let pad = strokePad(o)
                minX = min(minX, x0 - pad); minY = min(minY, y0 - pad)
                maxX = max(maxX, x1 + pad); maxY = max(maxY, y1 + pad)
            }
        }
        if !minX.isFinite { minX = 0; minY = 0; maxX = 100; maxY = 100 }
        let w = maxX - minX, h = maxY - minY
        var defs: [String] = []
        var body: [String] = []
        for (i, o) in objects.enumerated() {
            let d = pathData(o["path"], dx: -minX, dy: -minY)
            if d.isEmpty { continue }
            var attrs: [String] = ["d=\"\(d)\""]
            if let name = o["name"] as? String, !name.isEmpty, !name.hasPrefix("<") {
                attrs.append("id=\"\(xml(name))\"")
            }
            let fills = o["fills"] as? [Any] ?? []
            if let fill = fills.last(where: { !($0 is NSNull) }) as? [String: Any] {
                attrs.append("fill=\"\(paint(fill, id: "f\(i)", defs: &defs))\"")
            } else {
                attrs.append("fill=\"none\"")
            }
            if (o["fillRule"] as? String)?.lowercased() == "evenodd" { attrs.append("fill-rule=\"evenodd\"") }
            let strokes = o["strokes"] as? [Any] ?? []
            if let stroke = strokes.last(where: { !($0 is NSNull) }) as? [String: Any],
               let p = stroke["paint"] as? [String: Any] {
                attrs.append("stroke=\"\(paint(p, id: "s\(i)", defs: &defs))\"")
                attrs.append("stroke-width=\"\(fmt(Bridge.num(stroke["width"]) ?? 1))\"")
                if let j = stroke["join"] as? String { attrs.append("stroke-linejoin=\"\(j)\"") }
                if let c = stroke["cap"] as? String { attrs.append("stroke-linecap=\"\(c)\"") }
                if let m = Bridge.num(stroke["miterLimit"]) { attrs.append("stroke-miterlimit=\"\(fmt(m))\"") }
            }
            if let op = Bridge.num(o["opacity"]), op < 1 { attrs.append("opacity=\"\(fmt(op))\"") }
            body.append("  <path \(attrs.joined(separator: " "))/>")
        }
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        out += "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(fmt(w))\" height=\"\(fmt(h))\" viewBox=\"0 0 \(fmt(w)) \(fmt(h))\">\n"
        if !defs.isEmpty { out += "  <defs>\n" + defs.joined(separator: "\n") + "\n  </defs>\n" }
        out += body.joined(separator: "\n") + "\n</svg>\n"
        return out
    }

    static func strokePad(_ o: [String: Any]) -> Double {
        let strokes = o["strokes"] as? [Any] ?? []
        let widths = strokes.compactMap { ($0 as? [String: Any]).flatMap { Bridge.num($0["width"]) } }
        return (widths.max() ?? 0) / 2
    }

    static func point(_ v: Any?) -> (Double, Double)? {
        guard let a = v as? [Any], a.count >= 2, let x = Bridge.num(a[0]), let y = Bridge.num(a[1]) else { return nil }
        return (x, y)
    }

    /// VectorCraft path form: {subpaths: [{closed, anchors: [{p, in?, out?}]}]}.
    static func pathData(_ path: Any?, dx: Double, dy: Double) -> String {
        guard let p = path as? [String: Any], let subs = p["subpaths"] as? [[String: Any]] else { return "" }
        var d = ""
        func pt(_ q: (Double, Double)) -> String { "\(fmt(q.0 + dx)),\(fmt(q.1 + dy))" }
        for sub in subs {
            let anchors = (sub["anchors"] as? [[String: Any]]) ?? []
            guard let first = anchors.first, let p0 = point(first["p"]) else { continue }
            d += "M\(pt(p0))"
            func segment(_ a: [String: Any], _ b: [String: Any]) {
                guard let pa = point(a["p"]), let pb = point(b["p"]) else { return }
                let c1 = point(a["out"]), c2 = point(b["in"])
                if c1 == nil && c2 == nil {
                    d += "L\(pt(pb))"
                } else {
                    d += "C\(pt(c1 ?? pa)) \(pt(c2 ?? pb)) \(pt(pb))"
                }
            }
            for k in 1..<max(anchors.count, 1) where anchors.count > 1 { segment(anchors[k - 1], anchors[k]) }
            if sub["closed"] as? Bool == true {
                if anchors.count > 1 { segment(anchors[anchors.count - 1], first) }
                d += "Z"
            }
        }
        return d
    }

    static func paint(_ p: [String: Any], id: String, defs: inout [String]) -> String {
        switch p["type"] as? String {
        case "solid":
            return hex(p["color"])
        case "gradient":
            guard let g = p["gradient"] as? [String: Any] else { return "none" }
            let stops = (g["stops"] as? [[String: Any]] ?? []).map { s -> String in
                let off = Bridge.num(s["offset"]) ?? 0
                let op = Bridge.num(s["opacity"]) ?? 1
                return "      <stop offset=\"\(fmt(off))\" stop-color=\"\(hex(s["color"]))\" stop-opacity=\"\(fmt(op))\"/>"
            }.joined(separator: "\n")
            if (g["kind"] as? String) == "Radial" {
                defs.append("    <radialGradient id=\"\(id)\">\n\(stops)\n    </radialGradient>")
            } else {
                let a = (Bridge.num(p["angle"]) ?? 0) * .pi / 180
                let x1 = 0.5 - cos(a) / 2, y1 = 0.5 + sin(a) / 2
                let x2 = 0.5 + cos(a) / 2, y2 = 0.5 - sin(a) / 2
                defs.append("    <linearGradient id=\"\(id)\" x1=\"\(fmt(x1))\" y1=\"\(fmt(y1))\" x2=\"\(fmt(x2))\" y2=\"\(fmt(y2))\">\n\(stops)\n    </linearGradient>")
            }
            return "url(#\(id))"
        default:
            return "#808080"   // patterns: no SVG equivalent here
        }
    }

    static func hex(_ color: Any?) -> String {
        guard let c = color as? [String: Any] else { return "#000000" }
        var r = 0.0, g = 0.0, b = 0.0
        switch c["model"] as? String {
        case "rgb":
            r = Bridge.num(c["r"]) ?? 0; g = Bridge.num(c["g"]) ?? 0; b = Bridge.num(c["b"]) ?? 0
        case "gray":
            let k = Bridge.num(c["k"]) ?? 0; r = 1 - k; g = r; b = r
        case "cmyk":
            let cc = Bridge.num(c["c"]) ?? 0, m = Bridge.num(c["m"]) ?? 0
            let y = Bridge.num(c["y"]) ?? 0, k = Bridge.num(c["k"]) ?? 0
            r = (1 - cc) * (1 - k); g = (1 - m) * (1 - k); b = (1 - y) * (1 - k)
        case "lab":
            (r, g, b) = labToRGB(Bridge.num(c["l"]) ?? 0, Bridge.num(c["a"]) ?? 0, Bridge.num(c["b"]) ?? 0)
        default: break
        }
        func h(_ v: Double) -> String { String(format: "%02x", Int((min(max(v, 0), 1) * 255).rounded())) }
        return "#\(h(r))\(h(g))\(h(b))"
    }

    static func labToRGB(_ l: Double, _ a: Double, _ bb: Double) -> (Double, Double, Double) {
        let fy = (l + 16) / 116, fx = fy + a / 500, fz = fy - bb / 200
        func f(_ t: Double) -> Double { t * t * t > 0.008856 ? t * t * t : (t - 16.0 / 116) / 7.787 }
        let x = 0.95047 * f(fx), y = f(fy), z = 1.08883 * f(fz)
        func g(_ c: Double) -> Double { c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        return (g(3.2406 * x - 1.5372 * y - 0.4986 * z),
                g(-0.9689 * x + 1.8758 * y + 0.0415 * z),
                g(0.0557 * x - 0.2040 * y + 1.0570 * z))
    }

    static func fmt(_ v: Double) -> String {
        var s = String(format: "%.3f", v)
        while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) { s.removeLast() }
        return s == "-0" ? "0" : s
    }

    static func xml(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
