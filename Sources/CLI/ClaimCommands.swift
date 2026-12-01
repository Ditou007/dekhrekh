import Foundation

/// `dekhrekh claim "<what I am working on>"`, with `--clear`, `--as <name>` and `--session`.
func runClaim(args: [String]) -> Never {
    let parsed: ClaimArgs
    switch ClaimArgs.parse(Array(args.dropFirst())) {
    case .success(let a): parsed = a
    case .failure(.usage(let why)):
        FileHandle.standardError.write("\(why)\n".data(using: .utf8)!)
        exit(2)
    }
    let statusline = SessionReader.readStatusline()
    let sessions = SessionReader.readSessions(statusline: statusline, includeStale: true)
    guard let me = Claims.callingSession(among: sessions) else {
        FileHandle.standardError.write("dekhrekh claim: run this from inside a Claude session (its shell tool)\n".data(using: .utf8)!)
        exit(2)
    }
    if let why = ambiguousClaim(parsed, runningSubagents: Claims.claimHolders(of: me, statusline: statusline) ?? []) {
        FileHandle.standardError.write("\(why)\n".data(using: .utf8)!)
        exit(3)
    }
    let whose = parsed.agent.map { "\($0) (a subagent of \(me.name))" } ?? me.name
    if parsed.clear {
        Claims.clear(me.id, agent: parsed.agent)
        print("cleared the claim for \(whose)")
        exit(0)
    }
    let cwd = FileManager.default.currentDirectoryPath
    let branch = Git.branch(at: cwd)
    do {
        try Claims.write(Claim(sessionId: me.id, agent: parsed.agent, note: parsed.note, cwd: cwd, branch: branch, at: Date()))
    } catch {
        FileHandle.standardError.write("dekhrekh claim: \(error.localizedDescription)\n".data(using: .utf8)!)
        exit(1)
    }
    print("claimed for \(whose): \(parsed.note)")
    // A subagent is also checked against its sibling subagents, which may share its checkout. Not
    // against its own session: that one started it there on purpose.
    let others = sessions.flatMap { s -> [(Session, Claim)] in
        let agents = Claims.agents(of: s.id, running: Claims.claimHolders(of: s, statusline: statusline))
        guard s.id == me.id else { return ([Claims.read(for: s.id)].compactMap { $0 } + agents).map { (s, $0) } }
        guard let mine = parsed.agent else { return [] }
        return agents.filter { $0.agent != mine }.map { (s, $0) }
    }
    let clash = others.filter { _, c in c.cwd == cwd || (c.branch != nil && c.branch == branch) }
    if !clash.isEmpty {
        Frame.open()
        print("Heads up: other claims on the same folder or branch:")
        clash.forEach { s, c in print("  \(s.name)\(c.agent.map { " / \($0)" } ?? ""): \(c.note)  [\(c.branch ?? "-") in \(c.cwd)]") }
        Frame.close()
    }
    exit(0)
}

func runClaims(json: Bool) -> Never {
    let statusline = SessionReader.readStatusline()
    let sessions = SessionReader.readSessions(statusline: statusline, includeStale: true)
    let rows = sessions.map { s in (s, Claims.read(for: s.id), Git.branch(at: s.cwd)) }
    if json {
        let out = rows.map { s, c, b -> [String: Any] in
            ["name": s.name, "session_id": s.id, "status": s.status.rawValue, "cwd": s.cwd,
             "branch": b ?? NSNull(), "claim": c?.note ?? NSNull(),
             "claimed_at": c.map { ISO8601DateFormatter().string(from: $0.at) as Any } ?? NSNull(),
             "agent_claims": Claims.agents(of: s.id, running: Claims.claimHolders(of: s, statusline: statusline)).map {
                 ["agent": $0.agent ?? "", "claim": $0.note, "cwd": $0.cwd, "branch": $0.branch ?? NSNull(),
                  "claimed_at": ISO8601DateFormatter().string(from: $0.at)] as [String: Any]
             }]
        }
        let data = try! JSONSerialization.data(withJSONObject: Frame.wrap(out),
                                               options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        print(String(data: data, encoding: .utf8)!)
        exit(0)
    }
    Frame.open()
    print("WHO IS WORKING ON WHAT (\(sessions.count) live sessions)")
    for (s, c, b) in rows {
        print("  \(s.name)  [\(s.status.rawValue)]")
        print("    folder \(s.cwd)\(b.map { "  branch \($0)" } ?? "")")
        print("    claim  \(c.map { "\($0.note)  (\(ago($0.at, now: Date())) ago)" } ?? "(none)")")
        for a in Claims.agents(of: s.id, running: Claims.claimHolders(of: s, statusline: statusline)) {
            print("      subagent \(a.agent ?? "?"): \(a.note)  (\(ago(a.at, now: Date())) ago)")
        }
    }
    Frame.close()
    exit(0)
}
