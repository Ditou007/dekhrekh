import SwiftUI

/// What a desk shows: one pose per thing a session can be doing, so the room reads from across it.
enum DeskMood: Equatable {
    case typing, reading, researching, testing(failed: Bool?), committing, shipping, delegating, planning,
         thinking, waiting, asking, sleeping

    static func of(_ s: Session, stage: SessionStage?, asking: Bool) -> DeskMood {
        if s.status == .waiting { return .waiting }
        if asking { return .asking }
        guard s.status == .busy || s.status == .shell else { return .sleeping }
        switch stage?.phase {
        case .editing: return .typing
        case .exploring: return .reading
        case .researching: return .researching
        case .testing: return .testing(failed: stage?.testsFailed)
        case .committing: return .committing
        case .shipping: return .shipping
        case .delegating: return .delegating
        case .planning: return .planning
        case .thinking, nil: return .thinking
        }
    }

    var needsYou: Bool { self == .waiting || self == .asking }
}

/// One desk, drawn in a 48 x 40 pixel grid: the person, their desk, and a prop for what they do.
struct DeskScene: View {
    static let size = (w: 48, h: 40)

    let look: Look
    let mood: DeskMood
    let helpers: [String]
    let frame: Int
    /// Seconds since the session started waiting, for the one-off pop of the "!" bubble.
    let waitingFor: TimeInterval
    let scale: CGFloat

    var body: some View {
        Canvas { ctx, _ in
            draw(Painter(ctx: ctx, scale: scale))
        }
        .frame(width: CGFloat(Self.size.w) * scale, height: CGFloat(Self.size.h) * scale)
    }

    private var f: Int { max(frame, 0) }

    /// The element at `i`, wrapping both ways, so no frame count or time can index out of range.
    private func cycle(_ values: [Int], _ i: Int) -> Int {
        values[((i % values.count) + values.count) % values.count]
    }

    private func draw(_ p: Painter) {
        let dark = Color.black.opacity(0.22)
        p.rect(4, 37, 40, 2, dark)                                  // shadow on the floor
        if mood == .planning { whiteboard(p) }
        if mood == .testing(failed: nil) || mood == .testing(failed: true) || mood == .testing(failed: false) {
            monitor(p)
        }
        p.rect(18, 13, 12, 1, Office.chair)                         // chair back
        p.rect(17, 14, 14, 12, Office.chair)
        person(p)
        desk(p)
        props(p)
        hands(p)
        bubble(p)
        helpersRow(p)
    }

    // MARK: person

    private var sleeping: Bool { mood == .sleeping }

    private func person(_ p: Painter) {
        let headY = sleeping ? 11 : 5
        let x = 18
        // Torso first, so the head sits over the collar.
        let torsoY = 14
        p.rect(x + 2, torsoY, 8, 1, look.shirt)
        p.rect(x + 1, torsoY + 1, 10, 9, look.shirt)
        p.rect(x + 1, torsoY + 1, 1, 9, look.shirtShade)
        p.rect(x + 10, torsoY + 1, 1, 9, look.shirtShade)
        p.rect(x + 5, torsoY, 2, 1, look.skin.opacity(0.9))         // collar opening
        head(p, x: x, y: headY)
    }

    private func head(_ p: Painter, x: Int, y: Int) {
        p.rect(x + 4, y + 7, 4, 2, look.skin)                       // neck
        p.rect(x + 2, y + 2, 8, 6, look.skin)                       // face
        p.rect(x + 3, y + 8, 6, 0, look.skin)
        p.rect(x + 3, y, 6, 1, look.hair)                           // hair
        p.rect(x + 2, y + 1, 8, 1, look.hair)
        p.rect(x + 2, y + 2, 1, 2, look.hair)
        p.rect(x + 9, y + 2, 1, 2, look.hair)
        switch look.hairStyle {
        case 1:
            p.rect(x + 1, y + 2, 1, 6, look.hair)
            p.rect(x + 10, y + 2, 1, 6, look.hair)
        case 2:
            p.rect(x + 5, y - 2, 2, 2, look.hair)
        default:
            p.rect(x + 4, y + 2, 3, 1, look.hair)                   // fringe
        }
        let eyeColor = Color(hex: 0x1E1B24)
        if sleeping {
            p.rect(x + 3, y + 5, 2, 1, eyeColor.opacity(0.7))
            p.rect(x + 7, y + 5, 2, 1, eyeColor.opacity(0.7))
            return
        }
        var dx = 0
        switch mood {
        case .reading: dx = (f / 6) % 2 == 0 ? -1 : 0
        case .researching: dx = cycle([-1, 0, 1, 0], f / 4)
        case .testing, .planning, .shipping, .delegating, .committing: dx = 1
        case .thinking: dx = (f / 8) % 2 == 0 ? 0 : 1
        default: dx = 0
        }
        // A blink now and then keeps a still face alive.
        let blink = f % 23 == 0
        let eyeH = blink ? 0 : 2
        p.rect(x + 3 + dx + 1, y + 4 + (blink ? 1 : 0), 1, max(eyeH, 1), eyeColor)
        p.rect(x + 7 + dx, y + 4 + (blink ? 1 : 0), 1, max(eyeH, 1), eyeColor)
        let mouth = mood == .waiting || mood == .asking ? 2 : 1
        p.rect(x + 5, y + 6 + (mouth == 2 ? 0 : 1), 2, mouth == 2 ? 1 : 0, Color(hex: 0x9B4A43))
        p.rect(x + 2, y + 6, 1, 1, Color(hex: 0xE89A8A).opacity(0.35))  // cheeks
        p.rect(x + 9, y + 6, 1, 1, Color(hex: 0xE89A8A).opacity(0.35))
    }

    private func hands(_ p: Painter) {
        let skin = look.skin
        switch mood {
        case .waiting:
            // Hand up, waving: the room's one loud gesture.
            let wave = (f / 2) % 2
            p.rect(16, 9, 2, 6, look.shirt)
            p.rect(15 - wave, 6, 3, 3, skin)
            p.rect(31, 22, 2, 2, skin)
        case .delegating:
            p.rect(30, 15, 5, 2, look.shirt)                        // arm out to the helpers
            p.rect(35, 15 + (f / 3) % 2, 2, 2, skin)
            p.rect(15, 22, 2, 2, skin)
        case .typing:
            p.rect(15, 22 + f % 2, 2, 2, skin)
            p.rect(31, 23 - f % 2, 2, 2, skin)
        case .sleeping:
            p.rect(15, 22, 3, 2, skin)
            p.rect(30, 22, 3, 2, skin)
        default:
            p.rect(15, 22, 2, 2, skin)
            p.rect(31, 22, 2, 2, skin)
        }
    }

    // MARK: desk and props

    private func desk(_ p: Painter) {
        // Laptop lid, seen from behind, hiding the lower torso.
        let lid = Office.metal
        p.rect(17, 17, 14, 7, lid)
        p.rect(17, 17, 14, 1, Office.metalLight)
        p.rect(23, 20, 2, 2, mood == .sleeping ? Office.metalLight : Office.paper.opacity(0.75))
        p.rect(16, 24, 16, 1, Office.metalLight)
        p.rect(3, 24, 42, 1, Office.deskEdge)                       // desk top
        p.rect(3, 25, 42, 2, Office.deskTop)
        p.rect(4, 27, 40, 9, Office.deskFront)
        p.rect(4, 31, 40, 1, Office.floorSeam.opacity(0.6))
        p.rect(22, 29, 4, 1, Office.deskEdge)                       // drawer handle
        p.rect(5, 36, 2, 2, Office.deskFront)
        p.rect(41, 36, 2, 2, Office.deskFront)
        // Desk lamp on the left: lit while the session works or wants you.
        let lit = mood != .sleeping
        p.rect(5, 23, 5, 1, Office.metal)
        p.rect(7, 17, 1, 6, Office.metalLight)
        p.rect(5, 15, 5, 2, lit ? Office.lamp : Office.metalLight)
        if lit { p.rect(4, 17, 7, 1, Office.lamp.opacity(0.25)) }
        // Mug, steaming while busy.
        p.rect(11, 21, 3, 3, Office.paper)
        p.rect(14, 22, 1, 1, Office.paper)
        if mood != .sleeping && !mood.needsYou {
            p.rect(12, 19 - f % 2, 1, 1, Office.paper.opacity(0.35))
        }
    }

    private func props(_ p: Painter) {
        switch mood {
        case .reading:
            // An open book; a page turns every few frames.
            p.rect(34, 21, 9, 3, Office.paper)
            p.rect(38, 21, 1, 3, Office.paperDim)
            if (f / 2) % 4 == 0 { p.rect(38, 18, 3, 3, Office.paper) }
            p.rect(35, 22, 2, 1, Office.paperFaint)
            p.rect(40, 22, 2, 1, Office.paperFaint)
        case .researching:
            p.rect(37, 16, 5, 6, Office.work)                       // globe
            p.rect(38, 15, 3, 1, Office.work)
            p.rect(38, 22, 3, 1, Office.work)
            p.rect(37 + (f % 4), 17, 1, 4, Office.pass)
            p.rect(39, 23, 1, 1, Office.metalLight)
        case .committing:
            let open = (f / 3) % 2 == 0
            p.rect(34, 18, 9, 6, Color(hex: 0xC49A6C))              // a box being packed
            p.rect(34, 18, 9, 1, Color(hex: 0xA88052))
            p.rect(38, 18, 1, 6, Color(hex: 0xE3D2A8))
            if open {
                p.rect(32, 16, 3, 2, Color(hex: 0xC49A6C))
                p.rect(42, 16, 3, 2, Color(hex: 0xC49A6C))
            }
        case .shipping:
            let lift = (f % 6)
            let y = 16 - lift
            p.rect(37, 24 - 1, 6, 1, Office.metal)                  // launch pad
            p.rect(39, y, 2, 1, Office.fail)
            p.rect(38, y + 1, 4, 5, Office.paper)
            p.rect(39, y + 2, 2, 1, Office.work)
            p.rect(37, y + 5, 1, 2, Office.fail)
            p.rect(42, y + 5, 1, 2, Office.fail)
            p.rect(39, y + 6, 2, 1 + f % 2, Office.lamp)
        case .delegating:
            p.rect(36, 19, 6, 5, Office.paper)                      // clipboard
            p.rect(38, 18, 2, 1, Office.metal)
            p.rect(37, 21, 4, 1, Office.paperFaint)
        default:
            break
        }
    }

    private func monitor(_ p: Painter) {
        // A second screen turned to us, so the result can be read from the room.
        p.rect(33, 9, 12, 10, Office.metal)
        p.rect(38, 19, 2, 5, Office.metal)
        p.rect(35, 23, 6, 1, Office.metal)
        let color: Color
        switch mood {
        case .testing(failed: true): color = Office.fail
        case .testing(failed: false): color = Office.pass
        default: color = Office.work
        }
        p.rect(34, 10, 10, 8, Office.night)
        let rows = 3
        for r in 0..<rows {
            let len = (r + f) % 4 + 4
            p.rect(35, 11 + r * 2, min(len, 8), 1, color.opacity(r == (f % rows) ? 1 : 0.6))
        }
    }

    private func whiteboard(_ p: Painter) {
        p.rect(33, 4, 13, 11, Office.paper)
        p.rect(33, 4, 13, 1, Office.metalLight)
        p.rect(36, 15, 1, 9, Office.metalLight)
        p.rect(42, 15, 1, 9, Office.metalLight)
        let lines = (f / 3) % 4 + 1
        for i in 0..<lines { p.rect(35, 6 + i * 2, cycle([7, 5, 8, 4], i), 1, Office.work.opacity(0.8)) }
        p.rect(43, 6, 2, 2, Office.needs)
    }

    // MARK: bubbles and helpers

    private func bubble(_ p: Painter) {
        let ink = Color(hex: 0x1E1B24)
        switch mood {
        case .waiting, .asking:
            // Pops up once when the wait starts, then holds still.
            // The status time can be a moment ahead of the frame's clock, so the wait can read as
            // negative; it then counts as just started.
            let step = waitingFor.isFinite ? Int(max(waitingFor, 0) * 4) : 99
            let pop = step < 5 ? cycle([3, 1, 0, -1, 0], step) : 0
            let color = Office.needs
            let b = p.moved(30, 0 + pop)
            b.rect(1, 0, 7, 9, color)
            b.rect(0, 1, 9, 7, color)
            b.rect(1, 9, 2, 1, color)
            b.rect(0, 10, 1, 1, color)
            if mood == .waiting {
                b.rect(4, 2, 1, 4, ink)
                b.rect(4, 7, 1, 1, ink)
            } else {
                b.rect(3, 2, 3, 1, ink)
                b.rect(6, 3, 1, 1, ink)
                b.rect(5, 4, 1, 1, ink)
                b.rect(4, 5, 1, 1, ink)
                b.rect(4, 7, 1, 1, ink)
            }
        case .thinking:
            let b = p.moved(31, 0)
            b.rect(1, 0, 9, 6, Office.paper)
            b.rect(0, 1, 11, 4, Office.paper)
            b.rect(1, 6, 1, 1, Office.paper)
            for i in 0..<3 {
                b.rect(2 + i * 3, 2, 2, 2, i <= (f / 2) % 3 ? ink : Office.paperDim)
            }
        case .sleeping:
            let rise = (f / 2) % 6
            let z = p.moved(31, 8 - rise)
            let c = Office.paperDim.opacity(1 - Double(rise) / 7)
            z.rect(0, 0, 4, 1, c); z.rect(2, 1, 1, 1, c); z.rect(1, 2, 1, 1, c); z.rect(0, 3, 4, 1, c)
        default:
            break
        }
    }

    /// Up to six helpers stand in front of the desk, back row first so the front row overlaps it.
    /// More than that are listed in the helpers pane, not drawn.
    private func helpersRow(_ p: Painter) {
        let spots = [(29, 27), (35, 27), (41, 27), (26, 31), (32, 31), (38, 31)]
        let shown = Array(helpers.prefix(spots.count).enumerated())
        for (i, id) in shown.sorted(by: { spots[$0.offset].1 < spots[$1.offset].1 }) {
            let l = Look(seed: id)
            let (x, y) = spots[i]
            let bob = (f + i) % 4 < 2 ? 0 : 1
            let h = p.moved(x, y + bob)
            h.rect(1, 0, 3, 1, l.hair)
            h.rect(0, 1, 5, 3, l.skin)
            h.rect(0, 1, 5, 1, l.hair)
            h.rect(1, 2, 1, 1, Color(hex: 0x1E1B24))
            h.rect(3, 2, 1, 1, Color(hex: 0x1E1B24))
            h.rect(0, 4, 5, 3, l.shirt)
            h.rect(1, 7, 1, 1, Office.metal)
            h.rect(3, 7, 1, 1, Office.metal)
        }
    }
}
