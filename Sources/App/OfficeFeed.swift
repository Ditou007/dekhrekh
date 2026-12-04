import SwiftUI

/// One thing that happened on the floor, for the timeline.
struct FeedEvent: Codable, Identifiable {
    enum Kind: String, Codable { case needs, fail, pass, work, info }

    var id = UUID()
    let at: Date
    /// Who did it, as shown: an employee or helper name, or "CI".
    let who: String
    /// Seed for the coloured square, so it matches the character's shirt.
    let lookSeed: String?
    let text: String
    let kind: Kind

    var color: Color {
        switch kind {
        case .needs: return Office.needs
        case .fail: return Office.fail
        case .pass: return Office.pass
        case .work: return Office.work
        case .info: return Office.paperDim
        }
    }
}

/// Today's timeline, kept in the state folder so a restart of the app does not wipe it.
enum FeedLog {
    static let maxEvents = 400
    private static var url: URL { Config.stateDir.appendingPathComponent("office-timeline.json") }

    static func load() -> [FeedEvent] {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: url), let all = try? d.decode([FeedEvent].self, from: data) else { return [] }
        return all.filter { Calendar.current.isDateInToday($0.at) }
    }

    static func save(_ events: [FeedEvent]) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        guard let data = try? e.encode(events) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// Keeps today's events only, newest last, at most `maxEvents`.
    static func trimmed(_ events: [FeedEvent], now: Date = Date()) -> [FeedEvent] {
        Array(events.filter { Calendar.current.isDate($0.at, inSameDayAs: now) }.suffix(maxEvents))
    }
}

/// What changed between two scans, as timeline events. Pure, so the rules read in one place.
enum FeedDiff {
    struct Snapshot {
        let sessions: [Session]
        let stages: [String: SessionStage]
        let questions: [String: String]
        let waitReasons: [String: WaitReason]
        let subagents: [String: [RunningSubagent]]
    }

    static func events(from old: Snapshot, to new: Snapshot, staff: [String: Staff.Employee],
                       oldStaff: [String: Staff.Employee], now: Date) -> [FeedEvent] {
        var out: [FeedEvent] = []
        let before = Dictionary(old.sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func add(_ id: String, _ s: Session, _ text: String, _ kind: FeedEvent.Kind) {
            let e = staff[id] ?? oldStaff[id]
            out.append(FeedEvent(at: now, who: e?.name ?? s.name, lookSeed: e?.seed, text: text, kind: kind))
        }

        for s in new.sessions {
            guard let was = before[s.id] else {
                add(s.id, s, "started work in \(Staff.project(of: s))", .info)
                continue
            }
            let stage = new.stages[s.id]
            let oldStage = old.stages[s.id]
            if s.status == .waiting && was.status != .waiting {
                add(s.id, s, "needs your permission: " + (new.waitReasons[s.id]?.summary ?? "a prompt"), .needs)
            } else if let q = new.questions[s.id], old.questions[s.id] == nil {
                add(s.id, s, "asked you: " + q, .needs)
            } else if (was.status == .busy || was.status == .shell) && s.status == .idle {
                add(s.id, s, "finished its turn", .pass)
            } else if was.status == .idle && (s.status == .busy || s.status == .shell) {
                add(s.id, s, "got to work" + (stage?.lastPrompt.map { ": " + oneLine($0, max: 90) } ?? ""), .info)
            }
            if s.status == .busy || s.status == .shell, let p = stage?.phase, p != .thinking,
               p != oldStage?.phase || stage?.detail != oldStage?.detail, p != oldStage?.phase {
                add(s.id, s, "started \(p.rawValue)" + (stage?.detail.map { " (\($0))" } ?? ""), .work)
            }
            if let failed = stage?.testsFailed, failed != oldStage?.testsFailed || stage?.detail != oldStage?.detail {
                add(s.id, s, (failed ? "tests failed" : "tests passed") + (stage?.detail.map { " (\($0))" } ?? ""),
                    failed ? .fail : .pass)
            }
            if let t = stage?.tasks {
                if let o = oldStage?.tasks, t.done > o.done {
                    add(s.id, s, "finished task \(t.done)/\(t.total)" + (o.current.map { ": \($0)" } ?? ""), .pass)
                } else if oldStage?.tasks == nil {
                    add(s.id, s, "planned \(t.total) task\(t.total == 1 ? "" : "s")", .info)
                }
            }
            let oldAgents = Set((old.subagents[s.id] ?? []).map(\.agentId))
            let newAgents = new.subagents[s.id] ?? []
            for a in newAgents where !oldAgents.contains(a.agentId) {
                add(s.id, s, "gave \(Staff.helperName(a.agentId)) a job: \(a.description)" + (a.model.map { " (\($0))" } ?? ""), .work)
            }
            let still = Set(newAgents.map(\.agentId))
            for a in old.subagents[s.id] ?? [] where !still.contains(a.agentId) {
                out.append(FeedEvent(at: now, who: Staff.helperName(a.agentId), lookSeed: a.agentId,
                                     text: "finished: \(a.description)", kind: .pass))
            }
        }
        let live = Set(new.sessions.map(\.id))
        for s in old.sessions where !live.contains(s.id) {
            add(s.id, s, "left (session closed)", .info)
        }
        return out
    }
}

extension FeedEvent {
    /// The shirt colour of whoever it is about.
    var swatch: Color {
        guard let seed = lookSeed else { return Office.paperFaint }
        return Look(seed: seed).shirt
    }
}

// MARK: Views

/// The timeline: what happened on the floor today, newest first.
struct TimelinePane: View {
    @ObservedObject var store: Store

    var body: some View {
        Pane(title: "On the floor today", trailing: store.feed.isEmpty ? nil : "\(store.feed.count) events") {
            if store.feed.isEmpty {
                Text("Nothing yet. Events appear here as sessions work: turns finished, tests run, questions, helpers.")
                    .font(Office.text(12)).foregroundColor(Office.paperDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(store.feed.reversed()) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(clock(e.at)).font(Office.text(11.5)).foregroundColor(Office.paperFaint)
                                .frame(width: 38, alignment: .leading)
                            Rectangle().fill(e.swatch).frame(width: 7, height: 7)
                            Text(e.who).font(Office.title(12.5)).lineLimit(1).fixedSize()
                            Text(e.text).font(Office.text(12.5)).foregroundColor(e.color).lineLimit(1).truncationMode(.tail)
                        }
                        .help(e.text)
                    }
                }
            }
            .scrollIndicators(.automatic)
        }
    }

    private func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}

/// Every running subagent: whose helper it is, its model, its job and what it is doing now.
struct HelpersPane: View {
    @ObservedObject var store: Store
    let staff: [String: Staff.Employee]
    let now: Date

    var body: some View {
        let rows = store.sessions.flatMap { s in (store.subagents[s.id] ?? []).map { (s, $0) } }
        Pane(title: "Helpers", trailing: rows.isEmpty ? "none working" : "\(rows.count) working") {
            if rows.isEmpty {
                Text("No subagents running. When a session hands out work, its helpers show here.")
                    .font(Office.text(12)).foregroundColor(Office.paperDim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(rows, id: \.1.agentId) { s, a in
                        row(s, a)
                    }
                }
            }
            .scrollIndicators(.automatic)
        }
    }

    private func row(_ s: Session, _ a: RunningSubagent) -> some View {
        let stage = store.subagentStages[a.agentId]
        let boss = staff[s.id]?.name ?? s.name
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                Rectangle().fill(Look(seed: a.agentId).shirt).frame(width: 8, height: 8)
                Text(Staff.helperName(a.agentId)).font(Office.title(13))
                Text("for \(boss)").font(Office.text(11.5)).foregroundColor(Office.paperFaint)
                Spacer(minLength: 4)
                if let m = a.model {
                    Text(m).font(Office.medium(11.5)).foregroundColor(Office.lamp.opacity(0.9))
                }
                Text(store.subagentFirstSeen[a.agentId].map { ago($0, now: now) } ?? "")
                    .font(Office.text(11)).foregroundColor(Office.paperFaint)
                    .help("Running for")
            }
            Text(a.description).font(Office.medium(12)).foregroundColor(Office.paper).lineLimit(1).padding(.leading, 15)
            Text(stage.map(\.summary).flatMap { $0.isEmpty ? nil : $0 } ?? "starting")
                .font(Office.text(11.5)).foregroundColor(stage?.testsFailed == true ? Office.fail : Office.work)
                .lineLimit(1).padding(.leading, 15)
        }
        .contentShape(Rectangle())
        .onTapGesture { TerminalFocus.focus(s) }
        .help("\(a.description)\nWorks for \(boss) in \(s.name). Click to go to that session.")
    }
}

/// A framed board on the floor, matching the wall objects.
private struct Pane<Content: View>: View {
    let title: String
    var trailing: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(Office.title(15))
                Spacer()
                if let trailing { Text(trailing).font(Office.text(12)).foregroundColor(Office.paperDim) }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Rectangle().fill(Office.night.opacity(0.97)))
        .overlay(Rectangle().stroke(Office.metal, lineWidth: 3))
        .shadow(color: .black.opacity(0.35), radius: 0, x: 4, y: 4)
    }
}
