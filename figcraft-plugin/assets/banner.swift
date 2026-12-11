// The FigCraft panel banner (848 × 168 px; FigCraft shows it 212 pt wide, so it stays sharp on
// Retina): the Overcraft icon and its name on a dark card that reads in both themes.
//   swift banner.swift "$PWD/logo-1024-crop.png" 26 26 26 "$PWD/banner.png"
//   base64 -i banner.png | tr -d "\n" > ../src/logo.b64
// logo-1024-crop.png: the app icon (overcraft/app/icon/Overcraft.icns, 1024 px) cut to its square.
import AppKit
let W = 848, H = 168
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let bg = NSColor(srgbRed: CGFloat(Double(CommandLine.arguments[2])!) / 255, green: CGFloat(Double(CommandLine.arguments[3])!) / 255,
                 blue: CGFloat(Double(CommandLine.arguments[4])!) / 255, alpha: 1)
bg.setFill()
NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: W, height: H), xRadius: 36, yRadius: 36).fill()
let logo = NSImage(contentsOfFile: CommandLine.arguments[1])!
// Only the icon's middle (its arrows): its own rounded corners would show on the card.
let inset = logo.size.width * 0.12
logo.draw(in: NSRect(x: 8 + 152 * 0.12, y: 8 + 152 * 0.12, width: 152 * 0.76, height: 152 * 0.76),
          from: NSRect(x: inset, y: inset, width: logo.size.width - 2 * inset, height: logo.size.height - 2 * inset),
          operation: .sourceOver, fraction: 1)
let title = NSAttributedString(string: "Overcraft", attributes: [
    .font: NSFont.systemFont(ofSize: 62, weight: .bold), .foregroundColor: NSColor.white, .kern: 0.5])
title.draw(at: NSPoint(x: 176, y: 72))
let sub = NSAttributedString(string: "EffectCraft · VectorCraft", attributes: [
    .font: NSFont.systemFont(ofSize: 42, weight: .medium), .foregroundColor: NSColor(white: 0.68, alpha: 1)])
sub.draw(at: NSPoint(x: 178, y: 24))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[5]))
