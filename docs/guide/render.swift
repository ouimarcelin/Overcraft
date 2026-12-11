// Turns guide.html into the PDF shipped in the package: one A4 landscape page (842 × 595 pt)
// per <section class="page">, vector text and shapes. Before writing, it checks the layout and
// lists every element that runs under the footer, past the margins, out of its box, or over
// another block. Exit code 1 when it finds one.
//   swift render.swift guide.html "Guide Overcraft 1.1.0.pdf"
import AppKit
import WebKit
import PDFKit

let args = CommandLine.arguments
let input = URL(fileURLWithPath: args[1]).standardizedFileURL
let output = URL(fileURLWithPath: args[2])
let W: CGFloat = 842, H: CGFloat = 595

let check = """
(() => {
  const out = [];
  const label = el => {
    const c = typeof el.className === 'string' && el.className ? '.' + el.className.trim().split(/\\s+/).join('.') : '';
    return el.tagName.toLowerCase() + c + ' « ' + (el.textContent || '').trim().replace(/\\s+/g, ' ').slice(0, 45) + ' »';
  };
  document.querySelectorAll('section.page').forEach((pg, i) => {
    const n = 'page ' + (i + 1), P = pg.getBoundingClientRect();
    const foot = pg.querySelector('.foot'), F = foot ? foot.getBoundingClientRect().top : P.bottom;
    const boxes = '.card,.app,.note,.mock,td,th,.node,.where,.chip,.needrow > div,.term';
    pg.querySelectorAll('*').forEach(el => {
      if (el.closest('.foot') || el.closest('svg') || el.closest('.bleed')) return;
      const r = el.getBoundingClientRect();
      if (!r.width || !r.height) return;
      if (r.bottom > F - 3) out.push(n + ' : sous le pied de page de ' + Math.ceil(r.bottom - F + 3) + ' px : ' + label(el));
      if (r.left < P.left + 14 || r.right > P.right - 14) out.push(n + ' : hors marge : ' + label(el));
      const box = el.parentElement && el.parentElement.closest(boxes);
      if (box && !el.classList.contains('pin')) {
        const b = box.getBoundingClientRect();
        if (r.right > b.right + 1 || r.bottom > b.bottom + 1 || r.left < b.left - 1)
          out.push(n + ' : sort de son bloc : ' + label(el));
      }
      const cs = getComputedStyle(el);
      if (cs.overflow !== 'visible' && (el.scrollHeight > el.clientHeight + 1 || el.scrollWidth > el.clientWidth + 1))
        out.push(n + ' : contenu coupé : ' + label(el));
    });
    const blocks = [...pg.querySelectorAll('h1,h2,h3,p,li,tr,.card,.app,.note,.term,.mock,.node,.chip,.where,img,.needrow > div,.legend li')]
      .filter(e => !e.closest('.foot'));
    for (let a = 0; a < blocks.length; a++) for (let b = a + 1; b < blocks.length; b++) {
      const A = blocks[a], B = blocks[b];
      if (A.contains(B) || B.contains(A)) continue;
      const r1 = A.getBoundingClientRect(), r2 = B.getBoundingClientRect();
      const ox = Math.min(r1.right, r2.right) - Math.max(r1.left, r2.left);
      const oy = Math.min(r1.bottom, r2.bottom) - Math.max(r1.top, r2.top);
      if (ox > 1 && oy > 1) out.push(n + ' : chevauchement : ' + label(A) + ' / ' + label(B));
    }
  });
  return [...new Set(out)].slice(0, 80).join('\\n');
})()
"""

final class Renderer: NSObject, WKNavigationDelegate {
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 842, height: 595))
    var done = false, failed = false
    func start() {
        web.navigationDelegate = self
        web.loadFileURL(input, allowingReadAccessTo: input.deletingLastPathComponent())
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Print mode (no gaps or shadows between pages), then size the view to the whole document.
        webView.evaluateJavaScript("document.body.classList.add('pdf'); document.documentElement.scrollHeight") { h, _ in
            webView.frame = NSRect(x: 0, y: 0, width: W, height: CGFloat((h as? Double) ?? Double(H)))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.inspect() }
        }
    }
    func inspect() {
        web.evaluateJavaScript(check) { r, e in
            let report = (r as? String) ?? "check failed: \(String(describing: e))"
            if report.isEmpty { print("Mise en page : rien à signaler.") } else { print(report); self.failed = true }
            self.web.evaluateJavaScript("[...document.querySelectorAll('section.page')].map(p => p.getBoundingClientRect().top + scrollY)") { t, _ in
                self.capture(((t as? [Double]) ?? []).map { CGFloat($0) })
            }
        }
    }
    func capture(_ tops: [CGFloat]) {
        let doc = PDFDocument()
        var i = 0
        func next() {
            if i == tops.count {
                doc.write(to: output)
                print("\(tops.count) pages → \(output.path)")
                done = true
                return
            }
            let cfg = WKPDFConfiguration()
            cfg.rect = NSRect(x: 0, y: tops[i], width: W, height: H)
            web.createPDF(configuration: cfg) { result in
                if case .success(let data) = result, let one = PDFDocument(data: data), let page = one.page(at: 0) {
                    doc.insert(page, at: doc.pageCount)
                } else { print("page \(i + 1) failed"); self.failed = true }
                i += 1
                next()
            }
        }
        next()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let r = Renderer()
r.start()
while !r.done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
exit(r.failed ? 1 : 0)
