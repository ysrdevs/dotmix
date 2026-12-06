// Draws the Dotmix app icon: the dark squircle its sister apps share, with three faders made of glowing dots.
//
// Usage: swift Scripts/make-icon.swift <out-dir> [--sheet <png>]
//   Writes <out-dir>/AppIcon.icns (16 to 512 points, each with its @2x, through an .iconset and iconutil) and,
//   beside <out-dir>, docs/icon.png (512 px).
//   --sheet writes the icon at 256, 64, 32 and 16 px on a light and a dark background instead, the small ones
//   enlarged, to judge it.
//
// Every size is drawn at that size from the same code. The small ones are not the large one shrunk: the dots
// sit on whole pixels and the faders lose their small dots where there is no room for them.
import AppKit

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}
guard arguments.count >= 2, !arguments[1].hasPrefix("--") else {
    print("usage: make-icon.swift <out-dir> [--sheet <png>]")
    exit(1)
}
let outDir = URL(fileURLWithPath: arguments[1])

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// The app's dot colour, the deeper shade its glow falls off into, and the one dot of another colour that
/// every icon of the family has.
let pink: UInt32 = 0xF4609F
let deep: UInt32 = 0xE0357E
let green: UInt32 = 0x4DE68C
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func drawBackground(_ ctx: CGContext, side s: CGFloat, rect: CGRect) {
    let radius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.035, color: rgb(0x000000, 0.35))
    ctx.addPath(squircle)
    ctx.setFillColor(rgb(0x171A24))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let slate = CGGradient(colorsSpace: space, colors: [rgb(0x303850), rgb(0x131724)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(slate, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    let sheen = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    let top = CGPoint(x: rect.midX, y: rect.maxY)
    ctx.drawRadialGradient(sheen, startCenter: top, startRadius: 0, endCenter: top, endRadius: rect.width * 0.9, options: [])
    // The warmth the lit dots throw on the slate.
    let pool = CGGradient(colorsSpace: space, colors: [rgb(deep, 0.20), rgb(deep, 0.07), rgb(deep, 0)] as CFArray, locations: [0, 0.45, 1])!
    let middle = CGPoint(x: rect.midX, y: rect.midY)
    ctx.drawRadialGradient(pool, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: rect.width * 0.62, options: [])
    ctx.restoreGState()
}

/// A lit dot: a glow around it, and paler in the middle than at its rim.
func glowDot(_ ctx: CGContext, side s: CGFloat, center: CGPoint, radius: CGFloat, color: UInt32, level: CGFloat = 1, glow: Bool = true) {
    let disc = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    let small = s <= 32
    ctx.saveGState()
    if glow {
        ctx.setShadow(offset: .zero, blur: s * (small ? 0.03 : 0.06), color: rgb(color == pink ? deep : color, (small ? 0.55 : 0.95) * level))
    }
    ctx.setFillColor(rgb(color, level))
    if radius <= 1 { ctx.fill(disc) } else { ctx.fillEllipse(in: disc) }
    ctx.restoreGState()
    guard !small, level > 0.6 else { return }
    ctx.saveGState()
    ctx.addEllipse(in: disc)
    ctx.clip()
    let pale: UInt32 = color == pink ? 0xFFD9E8 : 0xD6FFE6
    let rim: UInt32 = color == pink ? 0xD93A80 : 0x35CF78
    let shine = CGGradient(colorsSpace: space, colors: [rgb(pale, 1), rgb(pale, 0.62), rgb(color, 0), rgb(rim, 0.5)] as CFArray, locations: [0, 0.33, 0.78, 1])!
    ctx.drawRadialGradient(shine, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    ctx.restoreGState()
}

/// Three faders: each a column of small dots with one large one, at a height of its own. The third knob is green.
func draw(_ ctx: CGContext, side s: CGFloat) {
    let inset = max((s * 0.098).rounded(.down), 1)
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    drawBackground(ctx, side: s, rect: rect)
    let w = rect.width
    // Places as parts of the squircle's side, from its top left.
    func point(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
        var p = CGPoint(x: rect.minX + u * w, y: rect.maxY - v * w)
        if s <= 16 { p = CGPoint(x: p.x.rounded(), y: p.y.rounded()) } else if s <= 64 { p = CGPoint(x: (p.x * 2).rounded() / 2, y: (p.y * 2).rounded() / 2) }
        return p
    }
    let columns: [CGFloat] = [0.27, 0.5, 0.73]
    let rows: [CGFloat] = [0.2, 0.35, 0.5, 0.65, 0.8]
    let knobs = [3, 1, 2]
    let colors: [UInt32] = [pink, pink, green]
    let tiny = s <= 16
    let small = s <= 32
    for (column, u) in columns.enumerated() {
        if tiny {
            // No room for dots between: a hairline for the track.
            ctx.setFillColor(rgb(pink, 0.28))
            let top = point(u, rows[0]), bottom = point(u, rows[4])
            ctx.fill(CGRect(x: top.x - 1, y: bottom.y - 1, width: 2, height: top.y - bottom.y + 2))
        } else {
            for (row, v) in rows.enumerated() where row != knobs[column] {
                glowDot(ctx, side: s, center: point(u, v), radius: max(w * (small ? 0.042 : 0.036), 1), color: pink, level: 0.55, glow: false)
            }
        }
    }
    for (column, u) in columns.enumerated() {
        glowDot(ctx, side: s, center: point(u, rows[knobs[column]]), radius: tiny ? 2 : max(w * 0.105, 1.5), color: colors[column])
    }
}

func render(pixels: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(ctx, side: CGFloat(pixels))
    return ctx.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let png = rep.representation(using: .png, properties: [:]) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do { try png.write(to: url) } catch { print("could not write \(url.path): \(error.localizedDescription)"); exit(1) }
}

if let sheet = option("--sheet") {
    let sizes = [(256, 1), (64, 2), (32, 4), (16, 6)]
    let gap = 28, pad = 30
    let cell = sizes.reduce(0) { $0 + $1.0 * $1.1 } + gap * (sizes.count - 1)
    let panel = cell + pad * 2
    let height = 256 + pad * 2
    let ctx = CGContext(data: nil, width: panel * 2, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .none
    for (half, hex) in [UInt32(0xE9ECF2), UInt32(0x1E1F22)].enumerated() {
        ctx.setFillColor(rgb(hex))
        ctx.fill(CGRect(x: half * panel, y: 0, width: panel, height: height))
        var x = half * panel + pad
        for (size, zoom) in sizes {
            ctx.draw(render(pixels: size), in: CGRect(x: x, y: pad, width: size * zoom, height: size * zoom))
            x += size * zoom + gap
        }
    }
    write(ctx.makeImage()!, to: URL(fileURLWithPath: sheet))
    print("wrote \(sheet)")
    exit(0)
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try? FileManager.default.removeItem(at: iconset)
let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, size) in sizes {
    write(render(pixels: size), to: iconset.appendingPathComponent("\(name).png"))
}
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let icns = outDir.appendingPathComponent("AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", "-o", icns.path, iconset.path]
do { try iconutil.run() } catch { print("could not run iconutil: \(error.localizedDescription)"); exit(1) }
iconutil.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
guard iconutil.terminationStatus == 0 else {
    print("iconutil failed")
    exit(1)
}
let preview = outDir.deletingLastPathComponent().appendingPathComponent("docs/icon.png")
write(render(pixels: 512), to: preview)
print("wrote \(icns.path) and \(preview.path)")
