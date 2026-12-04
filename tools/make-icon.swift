// Draws the app icon: someone at their desk in the office, with the amber "!" that means a
// session needs you. A 24 x 24 pixel scene inside the macOS rounded square.
// Run: swift tools/make-icon.swift && iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
import AppKit

let grid = 24
let canvas = 1024
let pixel = 34                      // 24 x 34 = 816: the icon's content area on Apple's 1024 grid
let inset = (canvas - grid * pixel) / 2

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let wall: UInt32 = 0x2B3552, wallLow: UInt32 = 0x232B44, trim: UInt32 = 0x46557D
let floor: UInt32 = 0x5B4030, seam: UInt32 = 0x4A3427
let sky: UInt32 = 0x1A2347, paper: UInt32 = 0xEFE8D8, lamp: UInt32 = 0xF6CF74, amber: UInt32 = 0xF5B83D
let skin: UInt32 = 0xF1C7A1, hair: UInt32 = 0x2A1E1A, shirt: UInt32 = 0x5FA8D3, shirtShade: UInt32 = 0x4B87AB
let deskEdge: UInt32 = 0xB58058, deskTop: UInt32 = 0x9A6B47, deskFront: UInt32 = 0x7B533A
let metal: UInt32 = 0x3A4258, metalLight: UInt32 = 0x58627E, ink: UInt32 = 0x1E1B24

func draw(_ ctx: CGContext) {
    func px(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ c: UInt32, _ a: CGFloat = 1) {
        ctx.setFillColor(color(c, a))
        // Flip y: the scene is drawn top-down.
        ctx.fill(CGRect(x: inset + x * pixel, y: canvas - inset - (y + h) * pixel, width: w * pixel, height: h * pixel))
    }
    // Rounded square, clipped, so the pixel scene sits inside the macOS icon shape.
    let shape = CGPath(roundedRect: CGRect(x: inset, y: inset, width: grid * pixel, height: grid * pixel),
                       cornerWidth: 180, cornerHeight: 180, transform: nil)
    ctx.addPath(shape)
    ctx.clip()

    px(0, 0, 24, 16, wall)                          // wall, with faint stripes
    for x in stride(from: 2, to: 24, by: 5) { px(x, 0, 1, 15, wallLow, 0.6) }
    px(0, 15, 24, 1, trim)
    px(0, 16, 24, 8, floor)                         // floor boards
    for y in [18, 21] { px(0, y, 24, 1, seam) }
    for (x, y) in [(5, 16), (14, 16), (9, 19), (19, 19), (3, 22), (16, 22)] { px(x, y, 1, 2, seam) }

    px(2, 2, 8, 7, trim)                            // window at night
    px(3, 3, 6, 5, sky)
    px(7, 3, 1, 1, paper); px(6, 4, 2, 1, paper)
    px(4, 4, 1, 1, paper, 0.7); px(5, 6, 1, 1, paper, 0.5)
    px(3, 6, 6, 2, 0x111733)
    px(4, 6, 1, 1, lamp, 0.8); px(7, 7, 1, 1, lamp, 0.8)

    px(9, 5, 6, 2, hair)                            // the person
    px(9, 7, 1, 2, hair); px(14, 7, 1, 2, hair)
    px(10, 7, 4, 4, skin); px(9, 9, 6, 2, skin)
    px(10, 8, 1, 1, ink); px(13, 8, 1, 1, ink)
    px(11, 11, 2, 1, skin)
    px(8, 12, 8, 4, shirt); px(8, 12, 1, 4, shirtShade); px(15, 12, 1, 4, shirtShade)

    px(9, 12, 6, 3, metal)                          // laptop lid
    px(9, 12, 6, 1, metalLight)
    px(11, 13, 2, 1, paper, 0.8)

    px(2, 15, 20, 1, deskEdge)                      // desk
    px(2, 16, 20, 1, deskTop)
    px(3, 17, 18, 4, deskFront)
    px(10, 18, 4, 1, deskEdge)
    px(3, 21, 1, 1, deskFront); px(20, 21, 1, 1, deskFront)

    px(3, 11, 3, 1, lamp)                           // desk lamp, lit
    px(4, 12, 1, 3, metalLight)
    px(17, 13, 2, 2, paper); px(19, 13, 1, 1, paper)  // mug

    px(16, 1, 6, 8, amber)                          // the "!" bubble
    px(15, 2, 8, 6, amber)
    px(16, 9, 2, 1, amber); px(16, 10, 1, 1, amber)
    px(18, 2, 2, 4, ink); px(18, 7, 2, 1, ink)
}

let out = URL(fileURLWithPath: "build/AppIcon.iconset")
try? FileManager.default.removeItem(at: out)
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let big = CGContext(data: nil, width: canvas, height: canvas, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
draw(big)
let master = big.makeImage()!

for (size, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = size * scale
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = px >= 256 ? .none : .high
    ctx.draw(master, in: CGRect(x: 0, y: 0, width: px, height: px))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}
print("wrote \(out.path)")
