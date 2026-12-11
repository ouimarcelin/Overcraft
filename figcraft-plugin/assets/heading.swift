// A section heading for the FigCraft panel, drawn as an image: a note leaves a big gap under
// itself, an image sits as close to the buttons as the banner does. 848 px wide (shown 212 pt
// wide, sharp on Retina), mid-grey text on transparent: it reads in the light and dark themes.
//   swift heading.swift "More actions to EffectCraft" "$PWD/heading-ec.png"
//   base64 -i heading-ec.png | tr -d "\n" > ../src/heading-ec.b64
import AppKit
let W = 848, H = 84
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let text = NSAttributedString(string: CommandLine.arguments[1], attributes: [
    .font: NSFont.systemFont(ofSize: 44, weight: .semibold),
    .foregroundColor: NSColor(srgbRed: 0.55, green: 0.55, blue: 0.55, alpha: 1)])
// FigCraft gives an image row a minimum height (about 21 pt) and centres a shorter image in it:
// the image fills that height, its text at the bottom (no descenders), so the gap above the
// buttons is the banner's.
text.draw(at: NSPoint(x: 2, y: -11))
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
