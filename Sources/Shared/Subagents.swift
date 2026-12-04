import Foundation

struct RunningSubagent: Codable {
    let agentId: String
    let description: String
    let lastActive: Date
    /// The model it runs on, from its meta file ("Opus 5.5"); nil when not recorded.
    var model: String? = nil
}

/// Subagents a session started that have not finished. They run inside the session's own process,
/// so a restart kills them and resuming the session does not bring them back.
enum Subagents {
    /// A subagent whose parent died never gets its `finished` flag; past this much silence it is
    /// not counted as running.
    static let staleSeconds: TimeInterval = 30 * 60

    /// Subagent logs sit next to the session's transcript, in `<session id>/subagents/`.
    static func dir(for s: Session, statusline: StatusFeeds) -> URL? {
        TranscriptReader.path(sessionId: s.id, statusline: statusline)?
            .deletingPathExtension().appendingPathComponent("subagents")
    }

    static func log(_ agentId: String, of s: Session, statusline: StatusFeeds) -> URL? {
        dir(for: s, statusline: statusline)?.appendingPathComponent("\(agentId).jsonl")
    }

    static func running(for s: Session, statusline: StatusFeeds, quietFor: TimeInterval = staleSeconds) -> [RunningSubagent] {
        guard let dir = dir(for: s, statusline: statusline) else { return [] }
        let fm = FileManager.default
        let metas = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".meta.json") }
        let now = Date()
        return metas.compactMap { meta -> RunningSubagent? in
            guard let data = try? Data(contentsOf: meta),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  o["finished"] as? Bool != true
            else { return nil }
            let id = meta.lastPathComponent.replacingOccurrences(of: ".meta.json", with: "")
            let log = dir.appendingPathComponent("\(id).jsonl")
            let modified = (try? fm.attributesOfItem(atPath: log.path)[.modificationDate] as? Date) ?? .distantPast
            guard now.timeIntervalSince(modified) < quietFor else { return nil }
            let model = (o["pickedEffortModel"] as? String ?? o["model"] as? String).map(ModelName.short)
            return RunningSubagent(agentId: id, description: o["description"] as? String ?? id, lastActive: modified, model: model)
        }
        .sorted { $0.lastActive > $1.lastActive }
    }
}

/// What a restart would interrupt right now.
struct RestartCheck {
    let busy: [Session]
    let subagents: [(session: Session, agents: [RunningSubagent])]

    var safe: Bool { busy.isEmpty && subagents.isEmpty }

    var blockers: [String] {
        busy.map { "\($0.name) is \($0.status.rawValue)" }
            + subagents.map { s, a in "\(a.count) subagent\(a.count == 1 ? "" : "s") running in \(s.name): \(a.map(\.description).joined(separator: ", "))" }
    }

    static func now(sessions: [Session], statusline: StatusFeeds) -> RestartCheck {
        let running = sessions.reduce(into: [String: [RunningSubagent]]()) { acc, s in
            let a = Subagents.running(for: s, statusline: statusline)
            if !a.isEmpty { acc[s.id] = a }
        }
        return RestartCheck(sessions: sessions, subagents: running)
    }

    /// Interactive sessions mid-turn, and every session with subagents still running.
    init(sessions: [Session], subagents: [String: [RunningSubagent]]) {
        busy = sessions.filter { !$0.isBackground && ($0.status == .busy || $0.status == .shell) }
        self.subagents = sessions.compactMap { s in subagents[s.id].map { (s, $0) } }
    }

    init(busy: [Session], subagents: [(session: Session, agents: [RunningSubagent])]) {
        self.busy = busy
        self.subagents = subagents
    }
}
