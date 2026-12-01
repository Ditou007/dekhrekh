import Foundation

/// What a session says it is working on, so another session can see it before touching the same
/// repo, branch or files. One file per session, plus one per subagent that claims with `--as`;
/// a claim dies with its session.
struct Claim {
    let sessionId: String
    /// The name a subagent claimed under; nil for the session's own claim.
    var agent: String? = nil
    let note: String
    let cwd: String
    let branch: String?
    let at: Date
}

enum Claims {
    static let dir = Config.stateDir.appendingPathComponent("claims")

    /// A subagent's claim file sits beside its session's: `<session id>.agent.<name>.json`.
    private static let agentInfix = ".agent."

    static func fileName(sessionId: String, agent: String?) -> String {
        agent.map { "\(sessionId)\(agentInfix)\($0).json" } ?? "\(sessionId).json"
    }

    /// A name safe to use in a file name: lower-case letters, digits, `-` and `_`; anything else
    /// becomes `-`. Lower case because the Mac's file system ignores case.
    static func agentName(_ raw: String) -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = String(String.UnicodeScalarView(raw.trimmingCharacters(in: .whitespaces).lowercased().unicodeScalars
            .map { allowed.contains($0) && $0.isASCII ? $0 : "-" }))
        let name = String(mapped.prefix(maxAgentName))
        return name.isEmpty || name.allSatisfy({ $0 == "-" }) ? nil : name
    }

    static let maxAgentName = 40

    static func read(for sessionId: String, agent: String? = nil) -> Claim? {
        let url = dir.appendingPathComponent(fileName(sessionId: sessionId, agent: agent))
        guard let data = try? Data(contentsOf: url),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let note = o["note"] as? String
        else { return nil }
        return Claim(sessionId: sessionId, agent: agent, note: note, cwd: o["cwd"] as? String ?? "",
                     branch: o["branch"] as? String,
                     at: Date(timeIntervalSince1970: (o["ts"] as? NSNumber)?.doubleValue ?? 0))
    }

    static func write(_ c: Claim) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var o: [String: Any] = ["note": c.note, "cwd": c.cwd, "ts": c.at.timeIntervalSince1970]
        if let b = c.branch { o["branch"] = b }
        try JSONSerialization.data(withJSONObject: o).write(to: dir.appendingPathComponent(fileName(sessionId: c.sessionId, agent: c.agent)),
                                                            options: .atomic)
    }

    static func clear(_ sessionId: String, agent: String? = nil) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(fileName(sessionId: sessionId, agent: agent)))
    }

    /// A subagent quiet this long, with no `finished` mark, has lost its parent; its claim can go.
    /// Longer than `Subagents.staleSeconds`: one in a long build is quiet but still working.
    static let keepQuietAgentClaims: TimeInterval = 86400

    /// The subagents whose claims should still be listed; nil when the session's transcript, and so
    /// its subagents, cannot be found.
    static func claimHolders(of s: Session, statusline: StatusFeeds) -> [RunningSubagent]? {
        guard TranscriptReader.path(sessionId: s.id, statusline: statusline) != nil else { return nil }
        return Subagents.running(for: s, statusline: statusline, quietFor: keepQuietAgentClaims)
    }

    /// Claims made by this session's subagents, oldest first. A subagent that ends without `--clear`
    /// leaves its file behind, so once the session has none unfinished (`running` empty, from
    /// `claimHolders`) they are removed instead of listed.
    static func agents(of sessionId: String, running: [RunningSubagent]?) -> [Claim] {
        let all = agents(of: sessionId)
        guard running?.isEmpty == true else { return all }
        all.forEach { clear(sessionId, agent: $0.agent) }
        return []
    }

    static func agents(of sessionId: String) -> [Claim] {
        let prefix = sessionId + agentInfix
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
            .map { String($0.dropFirst(prefix.count).dropLast(".json".count)) }
        return names.compactMap { read(for: sessionId, agent: $0) }.sorted { $0.at < $1.at }
    }

    /// The live session this process runs under: walk up parent pids until one is a session's pid.
    static func callingSession(among sessions: [Session]) -> Session? {
        let byPid = Dictionary(sessions.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var pid = getppid()
        for _ in 0..<32 where pid > 1 {
            if let s = byPid[pid] { return s }
            pid = parentPid(of: pid)
        }
        return nil
    }

    private static func parentPid(of pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }
}

/// The parts of a `claim` command line.
struct ClaimArgs: Equatable {
    var note = ""
    var clear = false
    /// `--as <name>`: a subagent claiming under its own name.
    var agent: String?
    /// `--session`: the session itself, while its subagents are running.
    var session = false

    private static let asPrefix = "--as="

    /// A usage error when the line cannot be used.
    static func parse(_ args: [String]) -> Result<ClaimArgs, ClaimError> {
        var out = ClaimArgs()
        var words: [String] = []
        var rest = args[...]
        while let a = rest.popFirst() {
            switch a {
            case "--clear": out.clear = true
            case "--session": out.session = true
            case "--as":
                guard let n = rest.popFirst(), !n.hasPrefix("--") else { return .failure(.usage("--as needs a name")) }
                out.agent = n
            case _ where a.hasPrefix(asPrefix): out.agent = String(a.dropFirst(asPrefix.count))
            case _ where a.hasPrefix("--"): return .failure(.usage("unknown option \(a)\n" + claimUsage))
            default: words.append(a)
            }
        }
        if let raw = out.agent {
            guard let name = Claims.agentName(raw) else { return .failure(.usage("--as needs a name made of letters, digits, - or _")) }
            out.agent = name
        }
        if out.agent != nil && out.session { return .failure(.usage("use --as <name> or --session, not both")) }
        out.note = words.joined(separator: " ")
        if !out.clear && out.note.isEmpty { return .failure(.usage(claimUsage)) }
        return .success(out)
    }
}

enum ClaimError: Error, Equatable {
    case usage(String)
}

let claimUsage = """
usage: dekhrekh claim "<repo, branch or files you are working on>"
       dekhrekh claim --as <name> "<...>"   from a subagent: a claim of its own, under its session
       dekhrekh claim --session "<...>"     the session itself, while its subagents are running
       add --clear (with the same --as or --session) to remove that claim
"""

/// Why a claim that names neither `--as` nor `--session` is refused: a subagent's shell runs under
/// its session's process with the same session id, so the two cannot be told apart, and a subagent
/// writing there would replace the session's own claim. Nil when it is safe.
func ambiguousClaim(_ a: ClaimArgs, runningSubagents: [RunningSubagent]) -> String? {
    guard a.agent == nil, !a.session, !runningSubagents.isEmpty else { return nil }
    return """
    dekhrekh claim: not recorded. This session has \(runningSubagents.count) subagent(s) running, and a \
    subagent's shell looks the same as the session's, so this could overwrite the session's claim.
      From a subagent:        dekhrekh claim --as <your-name> \(a.clear ? "--clear" : "\"...\"")
      From the session itself: dekhrekh claim --session \(a.clear ? "--clear" : "\"...\"")
    """
}
