import Foundation

/// The Claude account a profile is signed in to, read from `oauthAccount` in its `.claude.json`.
/// Several profiles can be signed in to one account, and `/login` can change it at any time, so
/// usage and moves key on this rather than on the profile.
struct SignedInAccount: Hashable {
    let uuid: String
    let email: String?
}

/// Profiles that share one account (or a profile whose account is unknown, on its own).
struct AccountGroup: Hashable {
    /// The account uuid, or `profile:<name>` when the profile's account is unknown.
    let key: String
    /// The signed-in email, or the profile's configured title as a fallback.
    let label: String
    let profiles: [Profile]

    var tags: String { profiles.map { $0.tag.isEmpty ? $0.name : $0.tag }.joined(separator: ", ") }
}

enum Accounts {
    enum Read: Equatable {
        case signedIn(SignedInAccount)
        case signedOut
        /// Missing, or caught mid-write: says nothing about who is signed in.
        case unreadable
    }

    /// What was last seen signed in to a profile, and since when. Kept in the state folder so the
    /// short-lived CLI knows it too.
    struct Seen: Equatable {
        let account: SignedInAccount?
        let since: TimeInterval
    }

    private struct Cached { let modified: Date; let read: Read }
    private static let lock = NSLock()
    private static var cache: [String: Cached] = [:]
    private static var stateFile: URL { Config.stateDir.appendingPathComponent("accounts.json") }

    /// Claude Code keeps `.claude.json` inside `CLAUDE_CONFIG_DIR` when that is set, and in the home
    /// folder (beside `~/.claude`, not in it) when it is not. For `~/.claude` either can apply, so
    /// the one written last wins.
    static func configFile(claudeDir: URL, home: URL = Config.home) -> URL {
        let inside = claudeDir.appendingPathComponent(".claude.json")
        let defaultDir = home.appendingPathComponent(".claude").resolvingSymlinksInPath().path
        guard claudeDir.resolvingSymlinksInPath().path == defaultDir else { return inside }
        let beside = home.appendingPathComponent(".claude.json")
        func modified(_ u: URL) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
        }
        guard let insideAt = modified(inside) else { return beside }
        guard let besideAt = modified(beside) else { return inside }
        return insideAt > besideAt ? inside : beside
    }

    static func parse(_ data: Data) -> Read {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .unreadable }
        guard let a = o["oauthAccount"] as? [String: Any] else { return .signedOut }
        let email = (a["emailAddress"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let uuid = (a["accountUuid"] as? String).flatMap({ $0.isEmpty ? nil : $0 }) ?? email else { return .signedOut }
        return .signedIn(SignedInAccount(uuid: uuid, email: email))
    }

    /// Re-parsed only when the file changes: it is a few hundred KB and the panel polls every 2 s.
    /// An unreadable read is not cached, so the next poll tries again.
    static func read(_ p: Profile) -> Read {
        let url = configFile(claudeDir: p.claudeDir)
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        else { return .unreadable }
        lock.lock()
        let hit = cache[url.path]
        lock.unlock()
        if let hit, hit.modified == modified { return hit.read }
        let read = (try? Data(contentsOf: url)).map(parse) ?? .unreadable
        guard read != .unreadable else { return read }
        lock.lock()
        cache[url.path] = Cached(modified: modified, read: read)
        lock.unlock()
        return read
    }

    /// Folds this read into what was seen before. An unreadable read keeps the last known account;
    /// a different account starts a new `since`. The first sighting has `since` 0: whatever the
    /// feeds hold already is taken as this account's.
    static func update(_ seen: Seen?, with read: Read, now: TimeInterval) -> Seen? {
        let account: SignedInAccount?
        switch read {
        case .signedIn(let a): account = a
        case .signedOut: account = nil
        case .unreadable: return seen
        }
        guard let seen else { return Seen(account: account, since: 0) }
        return seen.account?.uuid == account?.uuid ? seen : Seen(account: account, since: now)
    }

    /// Each profile's account as of now, by profile name, recording any switch in the state folder.
    static func current(_ profiles: [Profile] = Config.profiles) -> [String: Seen] {
        let stored = loadSeen()
        let now = Date().timeIntervalSince1970
        let fresh = profiles.reduce(into: [String: Seen]()) { acc, p in
            acc[p.name] = update(stored[p.name], with: read(p), now: now)
        }
        if fresh.contains(where: { stored[$0.key] != $0.value }) { saveSeen(stored.merging(fresh) { _, new in new }) }
        return fresh
    }

    /// Profiles grouped by the account they are signed in to, in config order.
    static func groups(_ profiles: [Profile] = Config.profiles, seen: [String: Seen]? = nil) -> [AccountGroup] {
        let seen = seen ?? current(profiles)
        func key(_ p: Profile) -> String { seen[p.name]?.account?.uuid ?? "profile:\(p.name)" }
        let order = profiles.map(key).reduce(into: [String]()) { acc, k in if !acc.contains(k) { acc.append(k) } }
        return order.map { k in
            let members = profiles.filter { key($0) == k }
            let email = members.lazy.compactMap { seen[$0.name]?.account?.email }.first
            return AccountGroup(key: k, label: email ?? members[0].title, profiles: members)
        }
    }

    static func group(of p: Profile, in groups: [AccountGroup]) -> AccountGroup? {
        groups.first { $0.profiles.contains(p) }
    }

    /// What to call a profile's account in messages: its email, else the configured title.
    static func label(for p: Profile) -> String { group(of: p, in: groups())?.label ?? p.title }

    private static func loadSeen() -> [String: Seen] {
        guard let data = try? Data(contentsOf: stateFile),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]]
        else { return [:] }
        return o.mapValues { v in
            let account = (v["uuid"] as? String).map { SignedInAccount(uuid: $0, email: v["email"] as? String) }
            return Seen(account: account, since: (v["since"] as? NSNumber)?.doubleValue ?? 0)
        }
    }

    private static func saveSeen(_ seen: [String: Seen]) {
        let o = seen.mapValues { s -> [String: Any] in
            var v: [String: Any] = ["since": s.since]
            if let a = s.account { v["uuid"] = a.uuid; v["email"] = a.email ?? NSNull() }
            return v
        }
        guard let data = try? JSONSerialization.data(withJSONObject: o, options: .sortedKeys) else { return }
        try? FileManager.default.createDirectory(at: Config.stateDir, withIntermediateDirectories: true)
        try? data.write(to: stateFile, options: .atomic)
    }
}
