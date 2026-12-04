import SwiftUI

/// Colours of the office. A late shift in a small studio: slate walls, a warm wood floor, desk-lamp
/// light, and status colours kept apart from the room so they always read as signals.
enum Office {
    static let night = Color(hex: 0x161B2B)
    static let wall = Color(hex: 0x2B3552)
    static let wallLow = Color(hex: 0x232B44)
    static let trim = Color(hex: 0x46557D)
    static let floor = Color(hex: 0x5B4030)
    static let floorSeam = Color(hex: 0x4A3427)
    static let floorLight = Color(hex: 0x6B4C38)
    static let lamp = Color(hex: 0xF6CF74)
    static let paper = Color(hex: 0xEFE8D8)
    static let paperDim = Color(hex: 0xB3AB97)
    static let paperFaint = Color(hex: 0x7D776A)
    static let pass = Color(hex: 0x74D39A)
    static let fail = Color(hex: 0xF2766B)
    static let needs = Color(hex: 0xF5B83D)
    static let work = Color(hex: 0x86BDEB)
    static let metal = Color(hex: 0x3A4258)
    static let metalLight = Color(hex: 0x58627E)
    static let deskTop = Color(hex: 0x9A6B47)
    static let deskFront = Color(hex: 0x7B533A)
    static let deskEdge = Color(hex: 0xB58058)
    static let chair = Color(hex: 0x2D3145)

    static func title(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold, design: .rounded) }
    static func text(_ size: CGFloat) -> Font { .system(size: size, weight: .regular, design: .rounded) }
    static func medium(_ size: CGFloat) -> Font { .system(size: size, weight: .medium, design: .rounded) }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

/// Draws in whole pixels of `scale` points, so every shape stays on the grid and crisp. Edges are
/// not antialiased: on a 1x display a view can sit half a pixel off the grid, and smoothing would
/// blur every pixel edge.
struct Painter {
    var ctx: GraphicsContext
    let scale: CGFloat
    var origin: CGPoint = .zero

    func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: Color) {
        guard w > 0, h > 0 else { return }
        ctx.fill(Path(CGRect(x: origin.x + CGFloat(x) * scale, y: origin.y + CGFloat(y) * scale,
                             width: CGFloat(w) * scale, height: CGFloat(h) * scale)), with: .color(color),
                 style: FillStyle(antialiased: false))
    }

    func dot(_ x: Int, _ y: Int, _ color: Color) { rect(x, y, 1, 1, color) }

    /// Rows of characters, each mapped to a colour; any character not in `palette` is see-through.
    func sprite(_ rows: [String], at x: Int, _ y: Int, _ palette: [Character: Color], flip: Bool = false) {
        for (r, row) in rows.enumerated() {
            let chars = Array(row)
            for (c, ch) in chars.enumerated() {
                guard let color = palette[ch] else { continue }
                rect(x + (flip ? chars.count - 1 - c : c), y + r, 1, 1, color)
            }
        }
    }

    func moved(_ dx: Int, _ dy: Int) -> Painter {
        var p = self
        p.origin = CGPoint(x: origin.x + CGFloat(dx) * scale, y: origin.y + CGFloat(dy) * scale)
        return p
    }
}

/// A 3x5 pixel numeral font for the big counts (tasks, limits). Drawn rather than typed so the
/// numbers belong to the room.
enum PixelDigits {
    private static let glyphs: [Character: [String]] = [
        "0": ["###", "#.#", "#.#", "#.#", "###"], "1": [".#.", "##.", ".#.", ".#.", "###"],
        "2": ["###", "..#", "###", "#..", "###"], "3": ["###", "..#", ".##", "..#", "###"],
        "4": ["#.#", "#.#", "###", "..#", "..#"], "5": ["###", "#..", "###", "..#", "###"],
        "6": ["###", "#..", "###", "#.#", "###"], "7": ["###", "..#", ".#.", ".#.", ".#."],
        "8": ["###", "#.#", "###", "#.#", "###"], "9": ["###", "#.#", "###", "..#", "###"],
        "/": ["..#", "..#", ".#.", "#..", "#.."], "%": ["#.#", "..#", ".#.", "#..", "#.#"],
        ":": ["...", ".#.", "...", ".#.", "..."], "h": ["#..", "#..", "###", "#.#", "#.#"],
        "m": ["...", "...", "###", "###", "#.#"], "d": ["..#", "..#", "###", "#.#", "###"],
        " ": ["...", "...", "...", "...", "..."], "-": ["...", "...", "###", "...", "..."],
        "+": ["...", ".#.", "###", ".#.", "..."],
    ]

    static func width(_ s: String) -> Int { max(s.count * 4 - 1, 0) }

    static func draw(_ s: String, _ p: Painter, x: Int, y: Int, color: Color) {
        for (i, ch) in s.enumerated() {
            p.sprite(glyphs[ch] ?? glyphs[" "]!, at: x + i * 4, y, ["#": color])
        }
    }
}

/// A string drawn in the pixel numeral font, sized to its own pixels.
struct PixelNumber: View {
    let text: String
    let color: Color
    var scale: CGFloat = 3

    var body: some View {
        Canvas { ctx, _ in
            PixelDigits.draw(text, Painter(ctx: ctx, scale: scale), x: 0, y: 0, color: color)
        }
        .frame(width: CGFloat(PixelDigits.width(text)) * scale, height: 5 * scale)
    }
}

/// How one person at a desk looks. Picked from the session id, so a character keeps its look
/// across polls and restarts of the app.
struct Look {
    let skin: Color
    let hair: Color
    let shirt: Color
    let shirtShade: Color
    let hairStyle: Int

    private static let skins: [UInt32] = [0xF1C7A1, 0xD9A47C, 0xB07850, 0x7E5238]
    private static let hairs: [UInt32] = [0x2A1E1A, 0x5A3A22, 0xC98B3F, 0x1F2430, 0x8E4B32, 0xD8D2C4]
    private static let shirts: [(UInt32, UInt32)] = [
        (0x5FA8D3, 0x4B87AB), (0xE07A5F, 0xB86249), (0x81B29A, 0x67907C), (0xF2CC8F, 0xC9A774),
        (0x9C89B8, 0x7E6E96), (0xEF8FA0, 0xC57483), (0x6C8EBF, 0x56729A), (0xC9CBA3, 0xA4A684),
    ]

    init(seed: String) {
        // FNV-1a: Swift's own hashValue changes on every launch.
        var h: UInt64 = 0xcbf29ce484222325
        for b in seed.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        let shirt = Self.shirts[Int(h % UInt64(Self.shirts.count))]
        skin = Color(hex: Self.skins[Int((h >> 8) % UInt64(Self.skins.count))])
        hair = Color(hex: Self.hairs[Int((h >> 16) % UInt64(Self.hairs.count))])
        self.shirt = Color(hex: shirt.0)
        shirtShade = Color(hex: shirt.1)
        hairStyle = Int((h >> 24) % 3)
    }
}
