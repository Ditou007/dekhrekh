import Foundation

/// How far a session is through what you last asked it, as a percentage, and where that number
/// comes from. Nothing in Claude Code records this, so it is taken from the best source there is.
struct SessionProgress: Equatable {
    enum Source: String {
        /// The session said so itself, with `dekhrekh progress`.
        case reported
        /// Done items in its task list.
        case tasks
        /// Helpers finished out of helpers started since your last prompt.
        case helpers
    }

    let percent: Int
    let source: Source
    /// The session's own words with a reported number; "4 of 7 tasks" or "12 of 21 helpers" otherwise.
    let note: String?

    var json: [String: Any] {
        ["percent": percent, "source": source.rawValue, "note": note as Any? ?? NSNull()]
    }
}

/// A percentage a session reported about itself.
struct ReportedProgress: Codable {
    let percent: Int
    let note: String?
    let at: Date
}

enum Progress {
    static var dir: URL { Config.stateDir.appendingPathComponent("progress") }

    static func write(_ p: ReportedProgress, sessionId: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        try e.encode(p).write(to: dir.appendingPathComponent("\(sessionId).json"), options: .atomic)
    }

    static func clear(sessionId: String) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(sessionId).json"))
    }

    static func reported(sessionId: String) -> ReportedProgress? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("\(sessionId).json")) else { return nil }
        return try? d.decode(ReportedProgress.self, from: data)
    }

    /// The most reliable number available: what the session reported for the current request,
    /// then its task list, then its helpers.
    static func current(for s: Session, stage: SessionStage?, statusline: StatusFeeds) -> SessionProgress? {
        let since = stage?.lastPromptAt ?? .distantPast
        if let r = reported(sessionId: s.id), r.at >= since {
            return SessionProgress(percent: clamp(r.percent), source: .reported, note: r.note)
        }
        if let t = stage?.tasks, t.total > 0 {
            return SessionProgress(percent: clamp(t.done * 100 / t.total), source: .tasks,
                                   note: "\(t.done) of \(t.total) tasks")
        }
        if let h = helpers(for: s, since: since, statusline: statusline), h.started > 0 {
            return SessionProgress(percent: clamp(h.finished * 100 / h.started), source: .helpers,
                                   note: "\(h.finished) of \(h.started) helpers finished")
        }
        return nil
    }

    /// Helpers started since `since` (by their meta file's creation) and how many have finished.
    static func helpers(for s: Session, since: Date, statusline: StatusFeeds) -> (started: Int, finished: Int)? {
        guard let dir = Subagents.dir(for: s, statusline: statusline) else { return nil }
        let fm = FileManager.default
        let metas = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".meta.json") }
        var started = 0
        var finished = 0
        for m in metas {
            let created = (try? m.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            guard created >= since,
                  let data = try? Data(contentsOf: m),
                  let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { continue }
            started += 1
            if o["finished"] as? Bool == true { finished += 1 }
        }
        return (started, finished)
    }

    private static func clamp(_ n: Int) -> Int { min(max(n, 0), 100) }
}
