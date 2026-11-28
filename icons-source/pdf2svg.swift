// Converts each page of icones.pdf into an SVG (paths, fill/stroke colours, line widths).
// Usage: swift pdf2svg.swift icones.pdf outdir
import Foundation
import CoreGraphics

final class State {
    var ctm = CGAffineTransform.identity
    var stack: [(CGAffineTransform, CGFloat, String, String)] = []
    var lineWidth: CGFloat = 1
    var fill = "#000000", stroke = "#000000"
    var path = ""
    var out: [String] = []
    var pageHeight: CGFloat = 0
    func pt(_ x: CGFloat, _ y: CGFloat) -> String {
        let p = CGPoint(x: x, y: y).applying(ctm)
        return String(format: "%.3f %.3f", p.x, pageHeight - p.y)
    }
    var scale: CGFloat { sqrt(abs(ctm.a * ctm.d - ctm.b * ctm.c)) }
    func emit(fill f: Bool, stroke s: Bool, evenOdd: Bool = false) {
        guard !path.isEmpty else { return }
        var a = "<path d=\"\(path)\""
        a += f ? " fill=\"\(fill)\"" : " fill=\"none\""
        if evenOdd && f { a += " fill-rule=\"evenodd\"" }
        if s { a += String(format: " stroke=\"%@\" stroke-width=\"%.3f\" stroke-linecap=\"round\" stroke-linejoin=\"round\"", stroke, lineWidth * scale) }
        out.append(a + "/>")
        path = ""
    }
}

func hex(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> String {
    String(format: "#%02x%02x%02x", Int(r * 255 + 0.5), Int(g * 255 + 0.5), Int(b * 255 + 0.5))
}
func pop(_ s: CGPDFScannerRef) -> CGFloat { var v: CGPDFReal = 0; CGPDFScannerPopNumber(s, &v); return v }

let args = CommandLine.arguments
let doc = CGPDFDocument(URL(fileURLWithPath: args[1]) as CFURL)!
let table = CGPDFOperatorTableCreate()!
func op(_ name: String, _ f: @escaping CGPDFOperatorCallback) { CGPDFOperatorTableSetCallback(table, name, f) }
func st(_ info: UnsafeMutableRawPointer?) -> State { Unmanaged<State>.fromOpaque(info!).takeUnretainedValue() }

op("q") { _, i in let s = st(i); s.stack.append((s.ctm, s.lineWidth, s.fill, s.stroke)) }
op("Q") { _, i in let s = st(i); if let t = s.stack.popLast() { (s.ctm, s.lineWidth, s.fill, s.stroke) = t } }
op("cm") { sc, i in let s = st(i); let f = pop(sc), e = pop(sc), d = pop(sc), c = pop(sc), b = pop(sc), a = pop(sc)
    s.ctm = CGAffineTransform(a: a, b: b, c: c, d: d, tx: e, ty: f).concatenating(s.ctm) }
op("w") { sc, i in st(i).lineWidth = pop(sc) }
op("rg") { sc, i in let b = pop(sc), g = pop(sc), r = pop(sc); st(i).fill = hex(r, g, b) }
op("RG") { sc, i in let b = pop(sc), g = pop(sc), r = pop(sc); st(i).stroke = hex(r, g, b) }
op("g") { sc, i in let v = pop(sc); st(i).fill = hex(v, v, v) }
op("G") { sc, i in let v = pop(sc); st(i).stroke = hex(v, v, v) }
op("m") { sc, i in let s = st(i); let y = pop(sc), x = pop(sc); s.path += "M" + s.pt(x, y) }
op("l") { sc, i in let s = st(i); let y = pop(sc), x = pop(sc); s.path += "L" + s.pt(x, y) }
op("c") { sc, i in let s = st(i); let y3 = pop(sc), x3 = pop(sc), y2 = pop(sc), x2 = pop(sc), y1 = pop(sc), x1 = pop(sc)
    s.path += "C" + s.pt(x1, y1) + " " + s.pt(x2, y2) + " " + s.pt(x3, y3) }
op("h") { _, i in st(i).path += "Z" }
op("re") { sc, i in let s = st(i); let h = pop(sc), w = pop(sc), y = pop(sc), x = pop(sc)
    s.path += "M" + s.pt(x, y) + "L" + s.pt(x + w, y) + "L" + s.pt(x + w, y + h) + "L" + s.pt(x, y + h) + "Z" }
op("S") { _, i in st(i).emit(fill: false, stroke: true) }
op("s") { _, i in let s = st(i); s.path += "Z"; s.emit(fill: false, stroke: true) }
op("f") { _, i in st(i).emit(fill: true, stroke: false) }
op("F") { _, i in st(i).emit(fill: true, stroke: false) }
op("f*") { _, i in st(i).emit(fill: true, stroke: false, evenOdd: true) }
op("B") { _, i in st(i).emit(fill: true, stroke: true) }
op("b") { _, i in let s = st(i); s.path += "Z"; s.emit(fill: true, stroke: true) }
op("n") { _, i in st(i).path = "" }

for n in 1...doc.numberOfPages {
    let page = doc.page(at: n)!
    let box = page.getBoxRect(.mediaBox)
    let state = State()
    state.pageHeight = box.height
    let stream = CGPDFContentStreamCreateWithPage(page)
    let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(state).toOpaque())
    CGPDFScannerScan(scanner)
    let svg = String(format: "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%.3f\" height=\"%.3f\" viewBox=\"0 0 %.3f %.3f\">\n", box.width, box.height, box.width, box.height)
        + state.out.joined(separator: "\n") + "\n</svg>\n"
    try! svg.write(toFile: "\(args[2])/icon\(n).svg", atomically: true, encoding: .utf8)
    print("icon\(n): \(state.out.count) paths")
}
