import Foundation

/// The Claude account a profile is signed in to, read from `oauthAccount` in its `.claude.json`.
struct SignedInAccount: Hashable {
    let uuid: String
    let email: String?
}

/// From `since` on, the profile's `.claude.json` named `account` (nil: signed out).
struct AccountSwitch: Equatable {
    let account: SignedInAccount?
    let since: TimeInterval
}

/// Profiles and sessions on one account (or a profile whose account is unknown, on its own).
struct AccountGroup: Hashable {
    /// The account uuid, or `profile:<name>` when the profile's account is unknown.
    let key: String
    /// The signed-in email, or the profile's configured title as a fallback.
    let label: String
    /// Profiles signed in to it, then profiles that only have a running session on it.
    let profiles: [Profile]

    var tags: String { profiles.map { $0.tag.isEmpty ? $0.name : $0.tag }.joined(separator: ", ") }
}

/// Who is signed in where. A profile's `.claude.json` says which account a new session there starts
/// on, but a running session keeps the account it started on or last ran `/login` with, so sessions
/// of one profile can be on different accounts. Usage and moves go by the session's account.
struct AccountMap {
    let groups: [AccountGroup]
    /// Account key per profile name: what a new session there would use.
    let profileKeys: [String: String]
    /// Account key per live session id: what that session is using.
    let sessionKeys: [String: String]
    /// Each profile's switches, for feeds of sessions that are no longer running.
    var histories: [String: [AccountSwitch]] = [:]

    func key(of p: Profile) -> String { profileKeys[p.name] ?? "profile:\(p.name)" }
    func key(of s: Session) -> String { sessionKeys[s.id] ?? key(of: s.profile) }
    func group(_ key: String) -> AccountGroup? { groups.first { $0.key == key } }
    func label(of p: Profile) -> String { group(key(of: p))?.label ?? p.title }
    func label(of s: Session) -> String { group(key(of: s))?.label ?? s.profile.title }

    /// Profiles whose running sessions are on more than one account, with how many: a `/login` in
    /// one session moves the profile's later sessions but not the ones already running.
    var splitProfiles: [(profile: Profile, accounts: Int)] {
        let all = groups.flatMap(\.profiles).reduce(into: [Profile]()) { acc, p in if !acc.contains(p) { acc.append(p) } }
        return all.compactMap { p in
            let n = groups.filter { $0.profiles.contains(p) }.count
            return n > 1 ? (p, n) : nil
        }
    }

    static func splitNote(_ p: Profile, _ n: Int) -> String {
        "\(p.tag.isEmpty ? p.name : p.tag): \(n) accounts in this profile (a running session keeps the account it signed in with)"
    }

    /// The account a status feed was written under: its session's, or, for a session that has
    /// ended, its profile's at the time of the write.
    func key(of feed: StatusFeed) -> String? {
        if let k = sessionKeys[feed.sessionId] { return k }
        guard let name = feed.widgetProfile else { return nil }
        let at = histories[name]?.last { $0.since <= feed.widgetTs ?? 0 }
        return at?.account?.uuid ?? profileKeys[name]
    }
}

enum Accounts {
    enum Read: Equatable {
        case signedIn(SignedInAccount)
        case signedOut
        /// Missing, or caught mid-write: says nothing about who is signed in.
        case unreadable
    }

    /// Switches kept per profile; older ones only matter to sessions that old.
    static let maxHistory = 20
    /// A switch this soon after a session's "Login successful" is taken to be that login's.
    static let loginWindow: TimeInterval = 300
    static let loginMarker = "Login successful</local-command-stdout>"

    private struct Cached { let modified: Date; let read: Read }
    private struct Logins { let size: UInt64; let times: [TimeInterval] }
    private static let lock = NSLock()
    private static var cache: [String: Cached] = [:]
    private static var loginCache: [String: Logins] = [:]
    private static var stateFile: URL { Config.stateDir.appendingPathComponent("accounts.json") }

    /// Claude Code keeps `.claude.json` inside `CLAUDE_CONFIG_DIR` when that is set, and in the home
    /// folder (beside `~/.claude`, not in it) when it is not. For `~/.claude` either can apply, so
    /// the one written last wins.
    static func configFile(claudeDir: URL, home: URL = Config.home) -> URL {
        let inside = claudeDir.appendingPathComponent(".claude.json")
        let defaultDir = home.appendingPathComponent(".claude").resolvingSymlinksInPath().path
        guard claudeDir.resolvingSymlinksInPath().path == defaultDir else { return inside }
        let beside = home.appendingPathComponent(".claude.json")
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
        guard let modified = modified(url) else { return .unreadable }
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

    /// Adds this read to a profile's switches. An unreadable read changes nothing. The first entry
    /// has `since` 0: whatever came before Dekhrekh first looked is taken as that account's.
    static func update(_ history: [AccountSwitch], with read: Read, now: TimeInterval) -> [AccountSwitch] {
        let account: SignedInAccount?
        switch read {
        case .signedIn(let a): account = a
        case .signedOut: account = nil
        case .unreadable: return history
        }
        guard let last = history.last else { return [AccountSwitch(account: account, since: 0)] }
        guard last.account?.uuid != account?.uuid else { return history }
        return Array((history + [AccountSwitch(account: account, since: now)]).suffix(maxHistory))
    }

    /// The account a session is on: the profile's at its start, or, if it ran `/login` since, the
    /// switch that login caused (a login to the account it already had causes none).
    static func account(startedAt: TimeInterval, logins: [TimeInterval], history: [AccountSwitch]) -> SignedInAccount? {
        func at(_ t: TimeInterval) -> SignedInAccount? { (history.last { $0.since <= t } ?? history.first)?.account }
        guard let login = logins.filter({ $0 >= startedAt }).max() else { return at(startedAt) }
        let caused = history.first { $0.since >= login && $0.since - login <= loginWindow }
        return caused.map(\.account) ?? at(login)
    }

    /// Times of "Login successful" in a transcript. Re-read only when the file has grown.
    static func logins(transcript: URL) -> [TimeInterval] {
        let size = ((try? FileManager.default.attributesOfItem(atPath: transcript.path))?[.size] as? NSNumber)?.uint64Value ?? 0
        lock.lock()
        let hit = loginCache[transcript.path]
        lock.unlock()
        if let hit, hit.size == size { return hit.times }
        let times = loginTimes(in: (try? Data(contentsOf: transcript)) ?? Data())
        lock.lock()
        loginCache[transcript.path] = Logins(size: size, times: times)
        lock.unlock()
        return times
    }

    static func loginTimes(in data: Data) -> [TimeInterval] {
        let marker = Data(loginMarker.utf8)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return data.split(separator: UInt8(ascii: "\n")).compactMap { line in
            guard line.range(of: marker) != nil,
                  let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  isLoginRecord(o),
                  let ts = o["timestamp"] as? String, let d = iso.date(from: ts)
            else { return nil }
            return d.timeIntervalSince1970
        }
    }

    /// The record `/login` itself writes, whose whole content is its output. The same words inside
    /// a tool result or a message (a session reading another transcript, say) are not a login.
    static func isLoginRecord(_ o: [String: Any]) -> Bool {
        let content = o["content"] as? String ?? (o["message"] as? [String: Any])?["content"] as? String
        return content == "<local-command-stdout>" + loginMarker
    }

    /// Reads every profile's `.claude.json`, records switches, and works out each live session's account.
    static func map(profiles: [Profile] = Config.profiles, sessions: [Session], statusline: StatusFeeds) -> AccountMap {
        let histories = currentHistories(profiles)
        let sessionAccounts = sessions.reduce(into: [String: SignedInAccount?]()) { acc, s in
            guard let history = histories[s.profile.name], let started = s.startedAt?.timeIntervalSince1970 else { return }
            // Logins only matter if the profile switched account after the session started.
            let switched = history.contains { $0.since > started }
            let logins = switched ? (TranscriptReader.path(sessionId: s.id, statusline: statusline).map(logins) ?? []) : []
            acc[s.id] = account(startedAt: started, logins: logins, history: history)
        }
        return map(profiles: profiles, histories: histories, sessions: sessions, sessionAccounts: sessionAccounts)
    }

    /// Groups profiles and sessions by account, in config order; accounts only a running session
    /// is still on come after the profile it runs in.
    static func map(profiles: [Profile], histories: [String: [AccountSwitch]], sessions: [Session],
                    sessionAccounts: [String: SignedInAccount?]) -> AccountMap {
        let profileAccount = histories.compactMapValues { $0.last?.account }
        let profileKeys = Dictionary(uniqueKeysWithValues: profiles.map { p in
            (p.name, profileAccount[p.name]?.uuid ?? "profile:\(p.name)")
        })
        let sessionKeys = sessionAccounts.reduce(into: [String: String]()) { acc, kv in
            if let a = kv.value { acc[kv.key] = a.uuid }
        }
        let emails = (Array(profileAccount.values) + sessionAccounts.values.compactMap { $0 })
            .reduce(into: [String: String]()) { acc, a in if let e = a.email { acc[a.uuid] = e } }

        // (key, profile) pairs: each profile's own account, then accounts its sessions are on.
        let pairs = profiles.flatMap { p -> [(String, Profile)] in
            let own = profileKeys[p.name]!
            let held = sessions.filter { $0.profile == p }.compactMap { sessionKeys[$0.id] }.filter { $0 != own }
            return ([own] + held).map { ($0, p) }
        }
        let order = pairs.map(\.0).reduce(into: [String]()) { acc, k in if !acc.contains(k) { acc.append(k) } }
        let groups = order.map { k -> AccountGroup in
            let members = pairs.filter { $0.0 == k }.map(\.1).reduce(into: [Profile]()) { acc, p in
                if !acc.contains(p) { acc.append(p) }
            }
            return AccountGroup(key: k, label: emails[k] ?? members[0].title, profiles: members)
        }
        return AccountMap(groups: groups, profileKeys: profileKeys, sessionKeys: sessionKeys, histories: histories)
    }

    /// Each profile's switches, updated with a fresh read and saved when they change.
    static func currentHistories(_ profiles: [Profile] = Config.profiles) -> [String: [AccountSwitch]] {
        let stored = loadHistories()
        let now = Date().timeIntervalSince1970
        let fresh = profiles.reduce(into: [String: [AccountSwitch]]()) { acc, p in
            acc[p.name] = update(stored[p.name] ?? [], with: read(p), now: now)
        }
        if fresh.contains(where: { stored[$0.key] != $0.value }) { saveHistories(stored.merging(fresh) { _, new in new }) }
        return fresh
    }

    private static func modified(_ u: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
    }

    private static func entry(_ v: [String: Any]) -> AccountSwitch {
        let account = (v["uuid"] as? String).map { SignedInAccount(uuid: $0, email: v["email"] as? String) }
        return AccountSwitch(account: account, since: (v["since"] as? NSNumber)?.doubleValue ?? 0)
    }

    private static func loadHistories() -> [String: [AccountSwitch]] {
        guard let data = try? Data(contentsOf: stateFile),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [:] }
        return o.compactMapValues { v in
            if let list = v as? [[String: Any]] { return list.map(entry) }
            // The first version kept one entry per profile.
            return (v as? [String: Any]).map { [entry($0)] }
        }
    }

    private static func saveHistories(_ histories: [String: [AccountSwitch]]) {
        let o = histories.mapValues { list in
            list.map { s -> [String: Any] in
                var v: [String: Any] = ["since": s.since]
                if let a = s.account { v["uuid"] = a.uuid; v["email"] = a.email ?? NSNull() }
                return v
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: o, options: .sortedKeys) else { return }
        try? FileManager.default.createDirectory(at: Config.stateDir, withIntermediateDirectories: true)
        try? data.write(to: stateFile, options: .atomic)
    }
}
