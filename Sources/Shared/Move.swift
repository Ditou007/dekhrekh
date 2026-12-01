import Foundation

/// Moves a session to another account when its own is near a usage limit: the session exits, and
/// the same conversation resumes in a new Ghostty tab under the other profile (same folder, model,
/// effort). This works because the profiles share `projects/`, where the transcripts live.
/// Only between profiles of the same `group`.
enum Move {
    /// From this much of the 5-hour or 7-day limit used, the panel offers to move.
    static let offerAtUsed = 85.0
    static let exitTimeoutSeconds: TimeInterval = 20

    enum Refusal: Error, CustomStringConvertible {
        case noTarget(String), background, busy, waiting(String), shell, subagents([String])
        case notFound, typingFailed(String), stillRunning, openFailed(String)

        var description: String {
            switch self {
            case .noTarget(let why): return why
            case .background: return "it is a background session with no terminal tab to exit"
            case .busy: return "it is mid-turn; wait for it to finish, then move it"
            case .waiting(let why): return "it is waiting on \(why); deal with that first"
            case .shell: return "a background shell is still running in it and would stop. Wait, or force it."
            case .subagents(let a): return "\(a.count) subagent(s) still running (\(a.joined(separator: ", "))); they would be lost. Wait, or force it."
            case .notFound: return "could not find its Ghostty tab"
            case .typingFailed(let e): return "could not type into its tab: \(e)"
            case .stillRunning: return "it did not exit within \(Int(exitTimeoutSeconds)) s after /exit; nothing was moved"
            case .openFailed(let e): return "it exited, but the new tab did not open: \(e). Resume it yourself with the command above."
            }
        }
    }

    /// How much of the tighter limit is used on an account, if that window has not reset yet.
    /// No data counts as 0.
    static func used(_ key: String, _ usage: [AccountUsage], now: Date = Date()) -> Double {
        guard let u = usage.first(where: { $0.account.key == key }) else { return 0 }
        return UsageWindow.allCases.compactMap { u[$0] }.filter { $0.resetsAt > now }.map(\.usedPercent).max() ?? 0
    }

    /// Whether this account's limits have been seen. An account that is already out never reports
    /// them (Claude Code only sends them with a successful reply), so unseen can mean full.
    static func seen(_ key: String, _ usage: [AccountUsage]) -> Bool {
        usage.contains { $0.account.key == key }
    }

    /// Profiles in the session's group that a new session would start on the session's own
    /// account: moving there frees no headroom.
    static func sameAccount(as s: Session, accounts: AccountMap, profiles: [Profile] = Config.profiles) -> [Profile] {
        profiles.filter { $0 != s.profile && $0.group == s.profile.group && accounts.key(of: $0) == accounts.key(of: s) }
    }

    /// Profiles on another account that can take this session, most headroom first.
    static func targets(for s: Session, usage: [AccountUsage], accounts: AccountMap,
                        profiles: [Profile] = Config.profiles) -> [Profile] {
        let same = sameAccount(as: s, accounts: accounts, profiles: profiles)
        func rank(_ p: Profile) -> (Int, Double) {
            let k = accounts.key(of: p)
            // Seen accounts with room first: an unseen one may be out.
            return (seen(k, usage) ? 0 : 1, used(k, usage))
        }
        return profiles
            .filter { $0 != s.profile && $0.group == s.profile.group && !same.contains($0) }
            .sorted { rank($0) < rank($1) }
    }

    /// The profile the panel offers, when the session's own account is near a limit and another has room.
    static func offer(for s: Session, usage: [AccountUsage], accounts: AccountMap) -> Profile? {
        guard !s.isBackground, used(accounts.key(of: s), usage) >= offerAtUsed,
              let t = targets(for: s, usage: usage, accounts: accounts).first,
              used(accounts.key(of: t), usage) < offerAtUsed else { return nil }
        return t
    }

    /// Handoff opens the new session in the same profile, so it starts on the profile's account,
    /// which need not be the one this session runs on. Nil when they are the same.
    static func handoffNote(for s: Session, usage: [AccountUsage], accounts: AccountMap) -> String? {
        let next = accounts.key(of: s.profile)
        guard next != accounts.key(of: s) else { return nil }
        let base = "the new session starts on \(accounts.label(of: s.profile)) (the profile's sign-in), not \(accounts.label(of: s))"
        if !seen(next, usage) { return base + "; its limits have not been seen, and an account that is out never reports them" }
        let u = used(next, usage)
        return u >= offerAtUsed ? base + String(format: ", and that account is at %.0f%% of a limit", u) : base
    }

    static func command(for s: Session, to target: Profile, statusline: StatusFeeds) -> String {
        let l = Handoff.launch(for: s, statusline: statusline)
        var cmd = target.launch + " --resume \(Shell.quote(s.id))"
        if let m = l.model { cmd += " --model \(Shell.quote(m))" }
        if let e = l.effort { cmd += " --effort \(Shell.quote(e))" }
        return cmd
    }

    /// Runs the move, blocking. `to` nil picks the target with the most headroom.
    static func run(_ s: Session, to: Profile?, statusline: StatusFeeds, usage: [AccountUsage], accounts: AccountMap,
                    force: Bool, progress: (String) -> Void) -> Result<Profile, Refusal> {
        let candidates = targets(for: s, usage: usage, accounts: accounts)
        let same = sameAccount(as: s, accounts: accounts)
        let account = accounts.label(of: s)
        if let to, same.contains(to) {
            return .failure(.noTarget("a new session on \(to.name) would use \(account), the account \(s.name) is on; moving there frees no headroom"))
        }
        guard let target = to ?? candidates.first else {
            if !same.isEmpty {
                return .failure(.noTarget("every other profile in the group \"\(s.profile.group)\" is signed in to \(account), the account \(s.name) is on; /login one of them to another account"))
            }
            return .failure(.noTarget("no other profile shares the group \"\(s.profile.group)\" with \(s.profile.name); set \"group\" in the config"))
        }
        guard candidates.contains(target) else {
            return .failure(.noTarget("\(target.name) is not in the same group as \(s.profile.name)"))
        }
        if s.isBackground { return .failure(.background) }
        switch s.status {
        case .busy: return .failure(.busy)
        case .waiting: return .failure(.waiting(WaitReasons.reason(for: s, statusline: statusline).summary))
        case .shell where !force: return .failure(.shell)
        default: break
        }
        let agents = Subagents.running(for: s, statusline: statusline)
        if !agents.isEmpty && !force { return .failure(.subagents(agents.map(\.description))) }

        let cmd = command(for: s, to: target, statusline: statusline)
        progress("resume command: \(cmd)")
        switch GhosttyInput.type("/exit", into: s) {
        case .typed: progress("asked \(s.name) to exit")
        case .notFound: return .failure(.notFound)
        case .failed(let e): return .failure(.typingFailed(e))
        }
        // Wait for the process to go, so two sessions never write one transcript.
        let deadline = Date().addingTimeInterval(exitTimeoutSeconds)
        while kill(s.pid, 0) == 0 {
            if Date() > deadline { return .failure(.stillRunning) }
            usleep(300_000)
        }
        progress("\(s.name) exited")
        if let err = Handoff.openTab(cwd: s.cwd, command: cmd) { return .failure(.openFailed(err)) }
        progress("resumed on \(target.name) (\(accounts.label(of: target))) in a new Ghostty tab")
        return .success(target)
    }
}
