// Regenerate the app icon: swift tools/make_icon.swift Nimopad/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

// Renders the Nimopad app icon ("n" + text cursor) at a given pixel size.
// macOS icon grid: 1024 canvas, 824×824 rounded body centred (100 px margin).
func renderIcon(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(pixels) / 1024
    ctx.scaleBy(x: s, y: s)
    // Flip so we can use the SVG's top-left coordinates.
    ctx.translateBy(x: 0, y: 1024); ctx.scaleBy(x: 1, y: -1)

    func c(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
    }
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Drop shadow under the squircle.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 28, color: c(0x000000, 0.35))
    ctx.addPath(shape); ctx.setFillColor(c(0x16181D)); ctx.fillPath()
    ctx.restoreGState()

    // Body: soft vertical gradient (lighter ink at the top).
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [c(0x2A2F38), c(0x15171C)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    // Subtle top sheen.
    let sheen = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [c(0xFFFFFF, 0.10), c(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 470), options: [])
    ctx.restoreGState()
    // Hairline inner border.
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: 184, cornerHeight: 184, transform: nil))
    ctx.setStrokeColor(c(0xFFFFFF, 0.10)); ctx.setLineWidth(4); ctx.strokePath()
    ctx.restoreGState()

    // The "n": SVG geometry (200-unit grid) mapped onto the body (scale 4.12, origin 100 - 8*4.12).
    let k: CGFloat = 824 / 184, o: CGFloat = 100 - 8 * k
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o + x * k, y: o + y * k) }
    let letter = CGMutablePath()
    letter.move(to: p(56, 142)); letter.addLine(to: p(56, 72))
    letter.move(to: p(56, 100))
    letter.addCurve(to: p(89, 72), control1: p(56, 82), control2: p(70, 72))
    letter.addCurve(to: p(122, 104), control1: p(109, 72), control2: p(122, 85))
    letter.addLine(to: p(122, 142))
    ctx.saveGState()
    ctx.addPath(letter)
    ctx.setLineWidth(20 * k); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setStrokeColor(c(0xF6F7F9)); ctx.strokePath()
    ctx.restoreGState()

    // The cursor, with a teal glow.
    let caret = CGPath(roundedRect: CGRect(origin: p(140, 50), size: CGSize(width: 12 * k, height: 104 * k)),
                       cornerWidth: 6 * k, cornerHeight: 6 * k, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 40, color: c(0x2DD4B0, 0.75))
    ctx.addPath(caret); ctx.setFillColor(c(0x2DD4B0)); ctx.fillPath()
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! renderIcon(pixels: points * scale).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: out.appendingPathComponent("Contents.json"))
try! renderIcon(pixels: 1024).write(to: out.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("icon-preview-1024.png"))
print("ok")
