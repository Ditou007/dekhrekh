import Foundation

/// The Claude account a profile is signed in to, read from `oauthAccount` in its `.claude.json`.
struct SignedInAccount: Hashable {
    let uuid: String
    let email: String?
}

/// The profile's `.claude.json` changed to `account` (nil: signed out) at some moment after `after`
/// (the last check that still saw the previous account) and no later than `since` (the check that
/// saw this one). `after` nil means the change was seen as it happened.
struct AccountSwitch: Equatable {
    let account: SignedInAccount?
    let since: TimeInterval
    var after: TimeInterval? = nil

    /// When the change may have happened.
    var earliest: TimeInterval { after ?? since }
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
    /// Account key per session id as last worked out while it ran, for feeds of ended sessions.
    var endedKeys: [String: String] = [:]
    /// Each profile's switches, for feeds of sessions never seen running.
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

    /// The account a status feed was written under: its session's while it runs, the one recorded
    /// for it once it has ended, else its profile's at the time of the write.
    func key(of feed: StatusFeed) -> String? {
        if let k = sessionKeys[feed.sessionId] ?? endedKeys[feed.sessionId] { return k }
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

    /// Profile state kept between runs: its switches and when it was last read.
    struct ProfileState: Equatable {
        var switches: [AccountSwitch]
        var checked: TimeInterval?
    }

    /// Switches kept per profile; older ones only matter to sessions that old.
    static let maxHistory = 20
    /// How often the last-read time is saved. A switch is placed within this (plus the gap between
    /// runs, when nothing was watching), so the panel's 2 s polls do not each rewrite the file.
    static let checkedEvery: TimeInterval = 30
    /// A login record and the file change it causes are written moments apart, in either order.
    static let loginSlack: TimeInterval = 5
    /// Recorded session accounts are dropped this long after they were last confirmed.
    static let keepSessionsFor: TimeInterval = 7 * 86400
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

    /// Folds a read into a profile's state. An unreadable read changes nothing. The first entry has
    /// `since` 0: whatever came before Dekhrekh first looked is taken as that account's. A switch is
    /// placed between the last read and this one.
    static func update(_ state: ProfileState, with read: Read, now: TimeInterval) -> ProfileState {
        let account: SignedInAccount?
        switch read {
        case .signedIn(let a): account = a
        case .signedOut: account = nil
        case .unreadable: return state
        }
        let checked = state.checked.map { now - $0 < checkedEvery ? $0 : now } ?? now
        guard let last = state.switches.last else {
            return ProfileState(switches: [AccountSwitch(account: account, since: 0)], checked: now)
        }
        guard last.account?.uuid != account?.uuid else { return ProfileState(switches: state.switches, checked: checked) }
        let next = AccountSwitch(account: account, since: now, after: state.checked ?? last.since)
        return ProfileState(switches: Array((state.switches + [next]).suffix(maxHistory)), checked: now)
    }

    /// The account a session is on, or nil when it cannot be told. A session runs on the account its
    /// profile had when it started, until its own `/login`, which takes it to the switch that login
    /// caused (or keeps it, for a login to the account it already had). A session that started while
    /// a switch was unobserved cannot be placed on either side of it.
    static func account(startedAt: TimeInterval, logins: [TimeInterval], history: [AccountSwitch]) -> SignedInAccount? {
        func at(_ t: TimeInterval) -> SignedInAccount? { (history.last { $0.since <= t } ?? history.first)?.account }
        func unobserved(_ t: TimeInterval) -> Bool { history.contains { $0.earliest < t && t < $0.since } }
        if let login = logins.filter({ $0 >= startedAt }).max() {
            let caused = history.first { $0.earliest - loginSlack <= login && login <= $0.since + loginSlack }
            if let caused { return caused.account }
            return unobserved(login) ? nil : at(login)
        }
        return unobserved(startedAt) ? nil : at(startedAt)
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

    /// Reads every profile's `.claude.json`, records switches, works out each live session's account
    /// and remembers it for when the session has ended. Pass every live session, stale ones included.
    static func map(profiles: [Profile] = Config.profiles, sessions: [Session], statusline: StatusFeeds) -> AccountMap {
        let stored = loadState()
        let now = Date().timeIntervalSince1970
        let states = profiles.reduce(into: [String: ProfileState]()) { acc, p in
            acc[p.name] = update(stored.profiles[p.name] ?? ProfileState(switches: [], checked: nil), with: read(p), now: now)
        }
        let histories = states.mapValues(\.switches)
        let sessionAccounts = sessions.reduce(into: [String: SignedInAccount?]()) { acc, s in
            guard let history = histories[s.profile.name], let started = s.startedAt?.timeIntervalSince1970 else { return }
            // Logins only matter if the profile's account may have changed since the session started.
            let changed = history.contains { $0.since > started }
            let logins = changed ? (TranscriptReader.path(sessionId: s.id, statusline: statusline).map(logins) ?? []) : []
            acc[s.id] = account(startedAt: started, logins: logins, history: history)
        }
        let known = sessionAccounts.compactMapValues { $0 }
        let recorded = remember(known, in: stored.sessions, now: now)
        let profileState = stored.profiles.merging(states) { _, new in new }
        if profileState != stored.profiles || recorded != stored.sessions {
            saveState(State(profiles: profileState, sessions: recorded))
        }
        var m = map(profiles: profiles, histories: histories, sessions: sessions, sessionAccounts: sessionAccounts)
        m.endedKeys = recorded.mapValues(\.account.uuid)
        return m
    }

    struct RecordedSession: Equatable {
        let account: SignedInAccount
        let at: TimeInterval
    }

    /// Adds or refreshes the live sessions' accounts and drops ones not confirmed for a week. An
    /// unchanged entry keeps its time unless it is a day old, so steady polling does not rewrite.
    static func remember(_ live: [String: SignedInAccount], in recorded: [String: RecordedSession],
                         now: TimeInterval) -> [String: RecordedSession] {
        let kept = recorded.filter { now - $0.value.at < keepSessionsFor }
        return live.reduce(into: kept) { acc, kv in
            if let old = acc[kv.key], old.account == kv.value, now - old.at < 86400 { return }
            acc[kv.key] = RecordedSession(account: kv.value, at: now)
        }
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

    private static func modified(_ u: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
    }

    // MARK: State file

    struct State: Equatable {
        var profiles: [String: ProfileState]
        var sessions: [String: RecordedSession]
    }

    private static func account(_ v: [String: Any]) -> SignedInAccount? {
        (v["uuid"] as? String).map { SignedInAccount(uuid: $0, email: v["email"] as? String) }
    }

    private static func switchEntry(_ v: [String: Any]) -> AccountSwitch {
        AccountSwitch(account: account(v), since: (v["since"] as? NSNumber)?.doubleValue ?? 0,
                      after: (v["after"] as? NSNumber)?.doubleValue)
    }

    /// `{"profiles": {name: {"switches": [...], "checked": t}}, "sessions": {id: {...}}}`. Earlier
    /// versions kept `{name: [...]}` or `{name: {...}}` at the top level; those are read as switches.
    static func decodeState(_ data: Data) -> State {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return State(profiles: [:], sessions: [:])
        }
        guard let profiles = o["profiles"] as? [String: [String: Any]] else {
            let legacy = o.compactMapValues { v -> ProfileState? in
                if let list = v as? [[String: Any]] { return ProfileState(switches: list.map(switchEntry), checked: nil) }
                return (v as? [String: Any]).map { ProfileState(switches: [switchEntry($0)], checked: nil) }
            }
            return State(profiles: legacy, sessions: [:])
        }
        let sessions = (o["sessions"] as? [String: [String: Any]] ?? [:]).compactMapValues { v -> RecordedSession? in
            guard let a = account(v), let at = (v["at"] as? NSNumber)?.doubleValue else { return nil }
            return RecordedSession(account: a, at: at)
        }
        return State(
            profiles: profiles.mapValues { v in
                ProfileState(switches: (v["switches"] as? [[String: Any]] ?? []).map(switchEntry),
                             checked: (v["checked"] as? NSNumber)?.doubleValue)
            },
            sessions: sessions
        )
    }

    static func encodeState(_ s: State) -> Data? {
        func entry(_ a: SignedInAccount?) -> [String: Any] {
            guard let a else { return [:] }
            return ["uuid": a.uuid, "email": a.email ?? NSNull()]
        }
        let profiles = s.profiles.mapValues { p -> [String: Any] in
            var v: [String: Any] = ["switches": p.switches.map { sw -> [String: Any] in
                var e = entry(sw.account)
                e["since"] = sw.since
                if let after = sw.after { e["after"] = after }
                return e
            }]
            if let c = p.checked { v["checked"] = c }
            return v
        }
        let sessions = s.sessions.mapValues { r -> [String: Any] in entry(r.account).merging(["at": r.at]) { a, _ in a } }
        return try? JSONSerialization.data(withJSONObject: ["profiles": profiles, "sessions": sessions], options: .sortedKeys)
    }

    private static func loadState() -> State {
        (try? Data(contentsOf: stateFile)).map(decodeState) ?? State(profiles: [:], sessions: [:])
    }

    private static func saveState(_ s: State) {
        guard let data = encodeState(s) else { return }
        try? FileManager.default.createDirectory(at: Config.stateDir, withIntermediateDirectories: true)
        try? data.write(to: stateFile, options: .atomic)
    }
}
