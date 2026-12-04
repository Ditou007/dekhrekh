import AppKit
import SwiftUI

/// The office: a second-screen view of everything dekhrekh watches, for the times you start work,
/// step away, and come back. Sessions sit at desks on the floor; CI, pull requests, limits and the
/// machines hang on the wall. It reads only from `Store`, so it costs no extra polling.
struct OfficeView: View {
    @ObservedObject var store: Store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// About five frames a second: enough to read as alive, little enough to cost nothing.
    private static let frameSeconds = 0.2

    var body: some View {
        TimelineView(.animation(minimumInterval: Self.frameSeconds, paused: reduceMotion || !store.officeVisible)) { tl in
            let frame = reduceMotion ? 0 : Int(tl.date.timeIntervalSinceReferenceDate / Self.frameSeconds)
            GeometryReader { g in
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        WallBand(store: store, now: tl.date, frame: frame)
                            .frame(height: 132)
                        FloorView(store: store, frame: frame, now: tl.date)
                    }
                    WallColumn(store: store, frame: frame)
                        .frame(width: WallColumn.width)
                }
            }
        }
        .background(Office.night)
        .overlay(NeedsYouGlow(on: store.waitingCount + store.askingCount > 0))
        .foregroundColor(Office.paper)
        .environment(\.colorScheme, .dark)
    }
}

/// An amber edge around the room while any session wants you: visible from the corner of your eye.
private struct NeedsYouGlow: View {
    let on: Bool

    var body: some View {
        Rectangle()
            .strokeBorder(Office.needs.opacity(on ? 0.55 : 0), lineWidth: 5)
            .blur(radius: 6)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.6), value: on)
    }
}

// MARK: Wall band: window, the note of what changed, the clock

private struct WallBand: View {
    @ObservedObject var store: Store
    let now: Date
    let frame: Int

    var body: some View {
        ZStack(alignment: .bottom) {
            Canvas { ctx, size in
                let p = Painter(ctx: ctx, scale: 4)
                let w = Int(size.width / 4) + 1
                let h = Int(size.height / 4) + 1
                p.rect(0, 0, w, h, Office.wall)
                p.rect(0, h - 6, w, 6, Office.wallLow)
                p.rect(0, h - 7, w, 1, Office.trim)
                // Faint wallpaper stripes.
                for x in stride(from: 3, to: w, by: 8) { p.rect(x, 0, 1, h - 7, Office.wallLow.opacity(0.5)) }
            }
            HStack(alignment: .center, spacing: 22) {
                WindowView(now: now, frame: frame).frame(width: 112, height: 92)
                SinceNote(store: store, now: now)
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 8) {
                    FullScreenButton(store: store)
                    ClockView(now: now)
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
        }
    }
}

private struct FullScreenButton: View {
    @ObservedObject var store: Store

    var body: some View {
            Button { store.toggleOfficeFullScreen?() } label: {
                HStack(spacing: 5) {
                    Image(systemName: store.officeFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    Text(store.officeFullScreen ? "Leave full screen  esc" : "Full screen")
                }
                .font(Office.text(11.5))
                .foregroundColor(Office.paperDim)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Rectangle().fill(Office.night.opacity(0.6)))
            }
            .buttonStyle(.plain)
            .help("Full screen on this display. Esc or ctrl-cmd-F leaves it.")
    }
}

/// A window on the real time of day: sky, sun or moon, a few stars at night.
private struct WindowView: View {
    let now: Date
    let frame: Int

    var body: some View {
        Canvas { ctx, _ in
            let p = Painter(ctx: ctx, scale: 4)
            let hour = Calendar.current.component(.hour, from: now)
            let (sky, low): (UInt32, UInt32) = switch hour {
            case 6..<9: (0xF2A97E, 0xF6D29B)
            case 9..<17: (0x7FB7E0, 0xB9DCF0)
            case 17..<20: (0xC9739A, 0xF0A36B)
            default: (0x1A2347, 0x2C3866)
            }
            p.rect(0, 0, 28, 23, Office.trim)
            p.rect(1, 1, 26, 21, Color(hex: sky))
            p.rect(1, 14, 26, 8, Color(hex: low))
            let night = hour >= 20 || hour < 6
            if night {
                p.rect(19, 4, 4, 4, Office.paper)
                p.rect(18, 4, 1, 3, Color(hex: sky))
                for (i, s) in [(4, 4), (9, 8), (14, 3), (6, 11), (23, 11)].enumerated() {
                    p.dot(s.0, s.1, Office.paper.opacity((frame / 5 + i) % 4 == 0 ? 0.4 : 0.9))
                }
            } else {
                p.rect(19, 4, 4, 4, Office.lamp)
            }
            // City skyline, lights on at night.
            let skyline = [(1, 16, 5), (6, 13, 4), (10, 17, 6), (16, 12, 5), (21, 15, 6)]
            for (x, y, w) in skyline {
                p.rect(x, y, w, 22 - y, Color(hex: night ? 0x111733 : 0x55688C))
                if night {
                    for wy in stride(from: y + 2, to: 21, by: 3) where (x + wy + frame / 25) % 3 != 0 {
                        p.dot(x + 1 + (wy % 2), wy, Office.lamp.opacity(0.8))
                    }
                }
            }
            p.rect(13, 1, 1, 21, Office.trim)
            p.rect(1, 11, 26, 1, Office.trim)
            p.rect(0, 23, 28, 1, Office.wallLow)
        }
    }
}

private struct ClockView: View {
    let now: Date

    var body: some View {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let t = f.string(from: now)
        let d = DateFormatter()
        d.dateFormat = "EEEE d MMMM"
        return VStack(alignment: .trailing, spacing: 6) {
            PixelNumber(text: t, color: Office.lamp, scale: 6)
            Text(d.string(from: now)).font(Office.text(13)).foregroundColor(Office.paperDim)
        }
    }
}

/// What changed since you last looked at the office, as a note pinned to the wall.
private struct SinceNote: View {
    @ObservedObject var store: Store
    let now: Date

    var body: some View {
        let changes = store.officeChanges
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(changes.isEmpty ? quietTitle : "While you were away")
                    .font(Office.title(15))
                    .foregroundColor(Color(hex: 0x2A2530))
                if let seen = store.officeSeen, !changes.isEmpty {
                    Text("\(ago(seen.at, now: now)) ago")
                        .font(Office.text(12))
                        .foregroundColor(Color(hex: 0x6C6358))
                }
            }
            if changes.isEmpty {
                Text(quietLine)
                    .font(Office.text(12.5))
                    .foregroundColor(Color(hex: 0x4E463F))
            } else {
                FlowLines(items: changes)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 560, alignment: .leading)
        .background(
            ZStack(alignment: .top) {
                Rectangle().fill(Office.paper)
                Rectangle().fill(Office.fail).frame(width: 10, height: 10).offset(y: -3)  // pin
            }
            .shadow(color: .black.opacity(0.35), radius: 0, x: 3, y: 3)
        )
        .rotationEffect(.degrees(-0.6))
        .help("Clears when you click the office window.")
    }

    private var quietTitle: String {
        store.waitingCount + store.askingCount > 0 ? "Someone needs you" : "All quiet"
    }

    private var quietLine: String {
        let busy = store.sessions.filter { $0.status == .busy || $0.status == .shell }.count
        let needs = store.waitingCount + store.askingCount
        if needs > 0 { return "\(needs) session\(needs == 1 ? "" : "s") waiting on you. Click a desk to go there." }
        if busy > 0 { return "\(busy) session\(busy == 1 ? " is" : "s are") working. Nothing has changed since you looked." }
        return "No session is working. Nothing has changed since you looked."
    }
}

private struct FlowLines: View {
    let items: [OfficeChange]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(items.prefix(5)) { c in
                HStack(spacing: 7) {
                    Rectangle().fill(c.color).frame(width: 7, height: 7)
                    Text(c.text).font(Office.text(12.5)).foregroundColor(Color(hex: 0x2A2530)).lineLimit(1)
                }
            }
            if items.count > 5 {
                Text("and \(items.count - 5) more").font(Office.text(11.5)).foregroundColor(Color(hex: 0x6C6358))
            }
        }
    }
}

// MARK: Floor: one desk per session

private struct FloorView: View {
    @ObservedObject var store: Store
    let frame: Int
    let now: Date

    /// The desks take at most this share of the floor; the desk log below gets the rest.
    static let deskShare: CGFloat = 0.66

    var body: some View {
        GeometryReader { g in
            let staff = Staff.employees(for: store.sessions)
            let fit = Self.fit(count: store.sessions.count, in: CGSize(width: g.size.width, height: g.size.height * Self.deskShare))
            ZStack(alignment: .top) {
                FloorPlanks()
                if store.sessions.isEmpty {
                    VStack(spacing: 8) {
                        Text("The office is empty").font(Office.title(20))
                        Text("Sessions appear here as soon as Claude Code starts.").font(Office.text(13)).foregroundColor(Office.paperDim)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        desks(scale: fit.scale, compact: fit.compact, staff: staff)
                            .frame(height: min(fit.height, g.size.height * Self.deskShare))
                        DeskLog(store: store, staff: staff, now: now)
                            .padding(.horizontal, 22)
                            .padding(.bottom, 18)
                    }
                }
            }
        }
    }

    /// Narrower than this and the name plate cuts session names short.
    static let minCell: CGFloat = 250

    /// The largest desks that fit every session in `size`, and the height they need; past the
    /// smallest size the desks scroll.
    /// Full plates first; when even small desks do not fit, short plates (the desk log below has
    /// the rest of the detail).
    static func fit(count: Int, in size: CGSize) -> (scale: CGFloat, height: CGFloat, compact: Bool) {
        var last: (CGFloat, CGFloat, Bool) = (3, size.height, true)
        for compact in [false, true] {
            for s in stride(from: 6, through: 3, by: -1) {
                let scale = CGFloat(s)
                let cellW = max(CGFloat(DeskScene.size.w) * scale + 6, minCell) + 18
                let cellH = CGFloat(DeskScene.size.h) * scale + (compact ? 80 : 150) + 22
                let cols = max(Int((size.width - 44) / cellW), 1)
                let rows = (max(count, 1) + cols - 1) / cols
                let h = CGFloat(rows) * cellH + 36
                last = (scale, h, compact)
                if h <= size.height { return last }
            }
        }
        return last
    }

    private func desks(scale: CGFloat, compact: Bool, staff: [String: Staff.Employee]) -> some View {
        let cell = max(CGFloat(DeskScene.size.w) * scale + 6, Self.minCell)
        return ScrollView(.vertical) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cell, maximum: cell + 60), spacing: 18, alignment: .top)],
                      alignment: .center, spacing: 22) {
                ForEach(store.sessions) { s in
                    DeskCard(store: store, session: s, employee: staff[s.id], frame: frame, now: now, scale: scale, compact: compact)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 22)
            .padding(.bottom, 14)
        }
        .scrollIndicators(.never)
    }
}

private struct FloorPlanks: View {
    var body: some View {
        Canvas { ctx, size in
            let p = Painter(ctx: ctx, scale: 4)
            let w = Int(size.width / 4) + 1
            let h = Int(size.height / 4) + 1
            p.rect(0, 0, w, h, Office.floor)
            // Long boards of uneven length, each a slightly different tone, like a real floor.
            for (row, y) in stride(from: 0, to: h, by: 5).enumerated() {
                var x = -Int(Look.hash("row\(row)") % 40)
                var board = 0
                while x < w {
                    let len = 34 + Int(Look.hash("b\(row)-\(board)") % 30)
                    let tone = Look.hash("t\(row)-\(board)") % 3
                    if tone == 1 { p.rect(x, y + 1, len, 4, Office.floorLight.opacity(0.45)) }
                    if tone == 2 { p.rect(x, y + 1, len, 4, Office.floorSeam.opacity(0.35)) }
                    p.rect(x, y + 1, 1, 4, Office.floorSeam.opacity(0.8))
                    x += len
                    board += 1
                }
                p.rect(0, y, w, 1, Office.floorSeam.opacity(0.7))
            }
            // A soft shade near the wall, so the floor reads as going back.
            ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: 40)),
                     with: .linearGradient(Gradient(colors: [.black.opacity(0.35), .clear]),
                                           startPoint: .zero, endPoint: CGPoint(x: 0, y: 40)))
        }
    }
}

private struct DeskCard: View {
    @ObservedObject var store: Store
    let session: Session
    let employee: Staff.Employee?
    let frame: Int
    let now: Date
    let scale: CGFloat
    /// Name, model and activity only.
    var compact = false
    @ViewState private var hovering = false

    var body: some View {
        let stage = store.stages[session.id]
        let question = store.questions[session.id]
        let mood = DeskMood.of(session, stage: stage, asking: question != nil)
        let agents = store.subagents[session.id] ?? []
        VStack(spacing: 8) {
            DeskScene(look: employee?.look ?? Look(seed: session.id), mood: mood, helpers: agents.map(\.agentId),
                      frame: frame + phaseOffset, waitingFor: now.timeIntervalSince(session.statusSince), scale: scale)
                .opacity(session.isBackground ? 0.5 : 1)
            plate(stage: stage, mood: mood, question: question, agents: agents)
        }
        .contentShape(Rectangle())
        .onTapGesture { TerminalFocus.focus(session) }
        .onHover { hovering = $0 }
        .scaleEffect(hovering ? 1.02 : 1)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(tooltip(stage: stage, question: question, agents: agents))
    }

    /// Desks animate out of step with each other, or the room ticks like one machine.
    private var phaseOffset: Int { Int(Look.hash(session.id) % 7) }

    private func plate(stage: SessionStage?, mood: DeskMood, question: String?, agents: [RunningSubagent]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Rectangle().fill(statusColor(mood)).frame(width: 8, height: 8)
                Text(employee?.name ?? session.name).font(Office.title(15)).lineLimit(1)
                Spacer(minLength: 4)
                if let m = session.model {
                    Text(m + (session.effort.map { " · \($0)" } ?? ""))
                        .font(Office.medium(11))
                        .foregroundColor(Office.lamp.opacity(0.9))
                        .lineLimit(1)
                        .help("Model and effort of the main agent")
                }
            }
            HStack(spacing: 6) {
                Text(session.name).font(Office.medium(12)).foregroundColor(Office.paperDim).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                if let r = session.ctxRemaining {
                    Text("ctx \(Int((100 - r).rounded()))%")
                        .font(Office.text(11))
                        .foregroundColor(r <= Config.ctxCriticalRemaining ? Office.fail : Office.paperFaint)
                        .help("Context used")
                }
            }
            Text(activity(stage: stage, mood: mood))
                .font(Office.medium(12.5))
                .foregroundColor(activityColor(mood))
                .lineLimit(1)
                .truncationMode(.tail)
            if !compact {
                details(stage: stage, question: question, agents: agents)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 4).fill(Office.night.opacity(0.82)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(mood.needsYou ? Office.needs : .clear, lineWidth: 2))
    }

    @ViewBuilder
    private func details(stage: SessionStage?, question: String?, agents: [RunningSubagent]) -> some View {
            if let t = stage?.tasks, t.total > 0 {
                TaskBar(tasks: t)
            }
            if let q = question {
                Text(q).font(Office.text(12)).foregroundColor(Office.needs).lineLimit(2)
            } else if let why = store.waitReasons[session.id] {
                Text(why.summary).font(Office.text(12)).foregroundColor(Office.needs).lineLimit(2)
            } else if agents.isEmpty, let claim = store.claims[session.id] {
                Text(claim).font(Office.text(11.5)).foregroundColor(Office.paperFaint).lineLimit(1)
            }
            if !agents.isEmpty {
                HelperList(agents: agents, stages: store.subagentStages)
            }
    }

    private func activity(stage: SessionStage?, mood: DeskMood) -> String {
        let since = ago(session.statusSince, now: now)
        switch mood {
        case .waiting: return "Needs your permission · \(since)"
        case .asking: return "Asked you something · \(since)"
        case .sleeping:
            let last = stage?.phase.map { "last: \($0.rawValue)" } ?? "idle"
            return "Resting \(since) · \(last)"
        default:
            guard let phase = stage?.phase else { return "Thinking" }
            return phase.rawValue.capitalized + (stage?.detail.map { "  \($0)" } ?? "")
        }
    }

    private func statusColor(_ mood: DeskMood) -> Color {
        if mood.needsYou { return Office.needs }
        if mood == .sleeping { return Office.paperFaint }
        if mood == .testing(failed: true) { return Office.fail }
        return Office.work
    }

    private func activityColor(_ mood: DeskMood) -> Color {
        if mood.needsYou { return Office.needs }
        if mood == .sleeping { return Office.paperDim }
        if mood == .testing(failed: true) { return Office.fail }
        if mood == .testing(failed: false) { return Office.pass }
        return Office.work
    }

    private func tooltip(stage: SessionStage?, question: String?, agents: [RunningSubagent]) -> String {
        var lines = ["\(employee.map { "\($0.name), " } ?? "")\(session.name) (\(session.profile.name), \(session.status.rawValue) for \(ago(session.statusSince, now: now)))"]
        if let m = session.model { lines.append("Model: \(m)" + (session.effort.map { ", effort \($0)" } ?? "")) }
        if let s = stage, !s.summary.isEmpty { lines.append("Stage: \(s.summary)") }
        if let q = question { lines.append("Asks: \(q)") }
        if let w = store.waitReasons[session.id] { lines.append("Waiting on: \(w.summary)") }
        for a in agents {
            lines.append("Helper \(Staff.helperName(a.agentId))" + (a.model.map { " (\($0))" } ?? "") + ": \(a.description)")
        }
        if let c = store.claims[session.id] { lines.append("Working on: \(c)") }
        lines.append(session.cwd)
        lines.append("Click to go to its terminal.")
        return lines.joined(separator: "\n")
    }
}

/// What each subagent is doing. The square is the helper's shirt colour, so a line can be matched
/// to its little character at the desk.
private struct HelperList: View {
    let agents: [RunningSubagent]
    let stages: [String: SessionStage]
    static let shown = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(agents.prefix(Self.shown), id: \.agentId) { a in
                let stage = stages[a.agentId]
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Rectangle().fill(Look(seed: a.agentId).shirt).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 5) {
                            Text(Staff.helperName(a.agentId)).font(Office.title(11.5)).foregroundColor(Office.paper)
                            Text(a.description).font(Office.text(11.5)).foregroundColor(Office.paperDim).lineLimit(1)
                            Spacer(minLength: 2)
                            if let m = a.model {
                                Text(m).font(Office.medium(10.5)).foregroundColor(Office.lamp.opacity(0.8)).lineLimit(1).fixedSize()
                            }
                        }
                        Text(stage.map(\.summary).flatMap { $0.isEmpty ? nil : $0 } ?? "starting")
                            .font(Office.text(11)).foregroundColor(Office.work).lineLimit(1)
                    }
                }
                .help(a.description + (stage.map { "\n" + $0.summary } ?? ""))
            }
            if agents.count > Self.shown {
                Text("and \(agents.count - Self.shown) more helpers").font(Office.text(11)).foregroundColor(Office.paperFaint)
            }
        }
        .padding(.top, 2)
    }
}

/// Task-list progress as a row of cells, one per task, with the current one named.
private struct TaskBar: View {
    let tasks: TaskProgress

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(0..<min(tasks.total, 14), id: \.self) { i in
                    Rectangle()
                        .fill(i < scaled(tasks.done) ? Office.pass : Office.paperFaint.opacity(0.35))
                        .frame(width: 7, height: 9)
                }
            }
            PixelNumber(text: "\(tasks.done)/\(tasks.total)", color: tasks.done == tasks.total ? Office.pass : Office.paper, scale: 2)
            Text(tasks.done == tasks.total ? "all done" : (tasks.current ?? ""))
                .font(Office.text(11.5))
                .foregroundColor(Office.paperDim)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    /// Long lists share 14 cells.
    private func scaled(_ n: Int) -> Int {
        tasks.total <= 14 ? n : Int((Double(n) / Double(tasks.total) * 14).rounded(.down))
    }
}

extension Look {
    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }
}
