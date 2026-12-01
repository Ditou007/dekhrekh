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
    /// What was last worked out for each session while it ran, for feeds of ended sessions.
    var ended: [String: Accounts.RecordedSession] = [:]
    /// Sessions, live or ended, that could not be placed on either side of an unobserved switch.
    var unplaced: Set<String> = []
    /// Live sessions whose feed may hold another account's limits: no reply yet since their own
    /// `/login`, or not placeable on either side of an unobserved switch.
    var unconfirmed: Set<String> = []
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
    /// for it once it has ended, else its profile's at the time of the write. Nil for a feed whose
    /// limits may still be a previous account's.
    func key(of feed: StatusFeed) -> String? {
        if unconfirmed.contains(feed.sessionId) { return nil }
        if let k = sessionKeys[feed.sessionId] { return k }
        if unplaced.contains(feed.sessionId) { return nil }
        if let r = ended[feed.sessionId] { return r.replied ? r.account.uuid : nil }
        guard let name = feed.widgetProfile else { return nil }
        let ts = feed.widgetTs ?? 0
        // Written while a switch went unobserved: either account's.
        if histories[name]?.contains(where: { $0.earliest < ts && ts < $0.since }) == true { return nil }
        let at = histories[name]?.last { $0.since <= ts }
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
    private static let lock = NSLock()
    private static var cache: [String: Cached] = [:]
    private static var scans: [String: Scan] = [:]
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

    /// A session's account and when it took effect for that session: its start, or the `/login`
    /// that moved it there.
    struct Placement: Equatable {
        let account: SignedInAccount
        let since: TimeInterval
        let byLogin: Bool
    }

    /// Where a session is, or nil when it cannot be told. A session runs on the account its profile
    /// had when it started, until its own `/login`, which takes it to the switch that login caused
    /// (or keeps it, for a login to the account it already had). A session that started or logged in
    /// while a switch was unobserved cannot be placed, and of several logins inside one unobserved
    /// switch (`profileLogins`: every login in the profile's sessions) only the last took it.
    static func place(startedAt: TimeInterval, logins: [TimeInterval], history: [AccountSwitch],
                      profileLogins: [TimeInterval] = []) -> Placement? {
        func at(_ t: TimeInterval) -> SignedInAccount? { (history.last { $0.since <= t } ?? history.first)?.account }
        func unobserved(_ t: TimeInterval) -> Bool { history.contains { $0.earliest < t && t < $0.since } }
        func inWindow(_ sw: AccountSwitch, _ t: TimeInterval) -> Bool {
            sw.earliest - loginSlack <= t && t <= sw.since + loginSlack
        }
        guard let login = logins.filter({ $0 >= startedAt }).max() else {
            guard !unobserved(startedAt), let a = at(startedAt) else { return nil }
            return Placement(account: a, since: startedAt, byLogin: false)
        }
        if let caused = history.first(where: { inWindow($0, login) }) {
            guard !profileLogins.contains(where: { $0 > login + loginSlack && inWindow(caused, $0) }),
                  let a = caused.account else { return nil }
            return Placement(account: a, since: login, byLogin: true)
        }
        guard !unobserved(login), let a = at(login) else { return nil }
        return Placement(account: a, since: login, byLogin: true)
    }

    /// What a transcript says about sign-ins: its `/login` times, its first record's time (to tell
    /// whether it reaches back to the process start) and its latest reply's time.
    struct TranscriptFacts: Equatable {
        var logins: [TimeInterval] = []
        var first: TimeInterval?
        var lastReply: TimeInterval?
    }

    private struct Scan { var offset: UInt64; var facts: TranscriptFacts }

    /// Reads only what was appended since the last call; a file that shrank is read again.
    static func facts(transcript: URL) -> TranscriptFacts {
        let size = ((try? FileManager.default.attributesOfItem(atPath: transcript.path))?[.size] as? NSNumber)?.uint64Value ?? 0
        lock.lock()
        let cached = scans[transcript.path]
        lock.unlock()
        var scan = cached.flatMap { $0.offset <= size ? $0 : nil } ?? Scan(offset: 0, facts: TranscriptFacts())
        guard scan.offset < size, let handle = try? FileHandle(forReadingFrom: transcript) else { return scan.facts }
        defer { try? handle.close() }
        try? handle.seek(toOffset: scan.offset)
        let chunk = (try? handle.readToEnd()) ?? Data()
        // Stop at the last full line; a line still being written is read next time.
        guard let lastNewline = chunk.lastIndex(of: UInt8(ascii: "\n")) else { return scan.facts }
        let complete = chunk[chunk.startIndex...lastNewline]
        scan.facts = facts(in: Data(complete), adding: scan.facts)
        scan.offset += UInt64(complete.count)
        lock.lock()
        scans[transcript.path] = scan
        lock.unlock()
        return scan.facts
    }

    static func facts(in data: Data, adding known: TranscriptFacts = TranscriptFacts()) -> TranscriptFacts {
        let marker = Data(loginMarker.utf8)
        let reply = Data(#""type":"assistant""#.utf8)
        let stamp = Data(#""timestamp":""#.utf8)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out = known
        for line in data.split(separator: UInt8(ascii: "\n")) {
            let isLogin = line.range(of: marker) != nil
            let isReply = line.range(of: reply) != nil
            guard isLogin || isReply || (out.first == nil && line.range(of: stamp) != nil),
                  let o = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let ts = (o["timestamp"] as? String).flatMap(iso.date(from:))?.timeIntervalSince1970
            else { continue }
            if out.first == nil { out.first = ts }
            if isLogin && isLoginRecord(o) { out.logins.append(ts) }
            if o["type"] as? String == "assistant" && !isSyntheticReply(o) { out.lastReply = max(out.lastReply ?? ts, ts) }
        }
        return out
    }

    static func loginTimes(in data: Data) -> [TimeInterval] { facts(in: data).logins }

    /// An error Claude Code writes in the assistant's place (a limit or API error). No request
    /// succeeded, so the session's limits were not refreshed.
    static func isSyntheticReply(_ o: [String: Any]) -> Bool {
        o["isApiErrorMessage"] as? Bool == true || (o["message"] as? [String: Any])?["model"] as? String == "<synthetic>"
    }

    /// The record `/login` itself writes, whose whole content is its output. The same words inside
    /// a tool result or a message (a session reading another transcript, say) are not a login.
    static func isLoginRecord(_ o: [String: Any]) -> Bool {
        let content = o["content"] as? String ?? (o["message"] as? [String: Any])?["content"] as? String
        return content == "<local-command-stdout>" + loginMarker
    }

    /// A process is one run of Claude Code: `/clear` and `/resume` give it a new session id and a
    /// new transcript, but it keeps its sign-in.
    static func processKey(_ s: Session) -> String? {
        s.startedAt.map { "\(s.pid)@\(Int($0.timeIntervalSince1970 * 1000))" }
    }

    /// Where a live session is, given what was recorded for its process on earlier runs.
    static func place(_ s: Session, started: TimeInterval, history: [AccountSwitch], recorded: RecordedSession?,
                      facts: TranscriptFacts?, profileLogins: [TimeInterval]) -> Placement? {
        if let rec = recorded {
            let later = (facts?.logins ?? []).filter { $0 > rec.since + loginSlack }
            guard !later.isEmpty else { return Placement(account: rec.account, since: rec.since, byLogin: rec.byLogin) }
            return place(startedAt: rec.since, logins: later, history: history, profileLogins: profileLogins)
        }
        // With nothing recorded, a login is only visible in the current transcript; one that does not
        // reach back to the process start may have lost it to /clear.
        let changed = history.contains { $0.since > started }
        if changed && (facts?.first.map { $0 > started + loginSlack * 12 } ?? true) { return nil }
        return place(startedAt: started, logins: facts?.logins ?? [], history: history, profileLogins: profileLogins)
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
        // Transcripts are read only where a login could matter: the profile changed account since the
        // session was placed, the session is on another account than its profile (a /login there
        // to the profile's account causes no switch), or it still waits for its first reply after one.
        let facts = sessions.reduce(into: [String: TranscriptFacts]()) { acc, s in
            guard let history = histories[s.profile.name], let started = s.startedAt?.timeIntervalSince1970 else { return }
            let rec = processKey(s).flatMap { stored.processes[$0] }
            let from = rec?.since ?? started
            let elsewhere = rec.map { $0.account.uuid != history.last?.account?.uuid } ?? false
            let awaitingReply = stored.sessions[s.id].map { !$0.replied } ?? false
            guard history.contains(where: { $0.since > from }) || elsewhere || awaitingReply,
                  let path = TranscriptReader.path(sessionId: s.id, statusline: statusline) else { return }
            acc[s.id] = Self.facts(transcript: path)
        }
        let profileLogins = sessions.reduce(into: [String: [TimeInterval]]()) { acc, s in
            acc[s.profile.name, default: []] += facts[s.id]?.logins ?? []
        }
        let placements = sessions.reduce(into: [String: Placement]()) { acc, s in
            guard let history = histories[s.profile.name], let started = s.startedAt?.timeIntervalSince1970 else { return }
            acc[s.id] = place(s, started: started, history: history,
                              recorded: processKey(s).flatMap { stored.processes[$0] }, facts: facts[s.id],
                              profileLogins: profileLogins[s.profile.name] ?? [])
        }
        // A feed carries the limits of the last reply; after a /login, until the first reply on the
        // new account, they are still the old account's. Without a fresh read, what was found last
        // time still holds.
        func replied(_ s: Session, _ p: Placement) -> Bool {
            guard p.byLogin else { return true }
            if let f = facts[s.id] { return f.lastReply.map { $0 > p.since } ?? false }
            guard let old = stored.sessions[s.id], old.account == p.account, old.since == p.since else { return false }
            return old.replied
        }
        // A session that cannot be placed, in a profile that is signed in, may be on another account
        // than the profile's: its limits are not counted under either.
        let unplaced = Set(sessions.filter { s in
            placements[s.id] == nil && s.startedAt != nil && histories[s.profile.name]?.last?.account != nil
        }.map(\.id))
        let byProcess = sessions.reduce(into: [String: Placement]()) { acc, s in
            if let k = processKey(s), let p = placements[s.id] { acc[k] = p }
        }
        let bySession = sessions.reduce(into: [String: (Placement, Bool)]()) { acc, s in
            if let p = placements[s.id] { acc[s.id] = (p, replied(s, p)) }
        }
        let processes = remember(byProcess.mapValues { ($0, true) }, in: stored.processes, now: now)
        let ended = remember(bySession, in: stored.sessions, now: now)
        // Kept after they end, so their feeds stay uncounted; a session placed later leaves the list.
        let unplacedNow = stored.unplaced.filter { now - $0.value < keepSessionsFor && placements[$0.key] == nil }
            .merging(unplaced.map { ($0, stored.unplaced[$0] ?? now) }) { old, _ in old }
        let profileState = stored.profiles.merging(states) { _, new in new }
        if profileState != stored.profiles || processes != stored.processes || ended != stored.sessions
            || unplacedNow != stored.unplaced {
            saveState(State(profiles: profileState, processes: processes, sessions: ended, unplaced: unplacedNow))
        }
        var m = map(profiles: profiles, histories: histories, sessions: sessions,
                    sessionAccounts: placements.mapValues { Optional($0.account) })
        m.ended = ended
        m.unconfirmed = Set(bySession.filter { !$0.value.1 }.keys)
        m.unplaced = Set(unplacedNow.keys)
        return m
    }

    struct RecordedSession: Equatable {
        let account: SignedInAccount
        let since: TimeInterval
        let byLogin: Bool
        /// Whether a reply has come since `since`, so a feed carries this account's limits.
        let replied: Bool
        let at: TimeInterval
    }

    /// Adds or refreshes entries and drops ones not confirmed for a week. An unchanged entry keeps
    /// its time unless it is a day old, so steady polling does not rewrite the file.
    static func remember(_ live: [String: (Placement, Bool)], in recorded: [String: RecordedSession],
                         now: TimeInterval) -> [String: RecordedSession] {
        let kept = recorded.filter { now - $0.value.at < keepSessionsFor }
        return live.reduce(into: kept) { acc, kv in
            let (p, replied) = kv.value
            if let old = acc[kv.key], old.account == p.account, old.since == p.since, old.replied == replied,
               now - old.at < 86400 { return }
            acc[kv.key] = RecordedSession(account: p.account, since: p.since, byLogin: p.byLogin, replied: replied, at: now)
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
        /// By process (`processKey`): carries a session's account across `/clear` and `/resume`.
        var processes: [String: RecordedSession] = [:]
        /// By session id: for feeds of sessions that have ended.
        var sessions: [String: RecordedSession] = [:]
        /// Session ids that could not be placed, with when that was first found.
        var unplaced: [String: TimeInterval] = [:]
    }

    private static func account(_ v: [String: Any]) -> SignedInAccount? {
        (v["uuid"] as? String).map { SignedInAccount(uuid: $0, email: v["email"] as? String) }
    }

    private static func switchEntry(_ v: [String: Any]) -> AccountSwitch {
        AccountSwitch(account: account(v), since: (v["since"] as? NSNumber)?.doubleValue ?? 0,
                      after: (v["after"] as? NSNumber)?.doubleValue)
    }

    private static func recorded(_ raw: Any?) -> [String: RecordedSession] {
        (raw as? [String: [String: Any]] ?? [:]).compactMapValues { v in
            guard let a = account(v), let at = (v["at"] as? NSNumber)?.doubleValue else { return nil }
            return RecordedSession(account: a, since: (v["since"] as? NSNumber)?.doubleValue ?? 0,
                                   byLogin: v["byLogin"] as? Bool ?? false, replied: v["replied"] as? Bool ?? true, at: at)
        }
    }

    /// `{"profiles": {name: {"switches": [...], "checked": t}}, "processes": {...}, "sessions": {...}}`.
    /// Earlier versions kept `{name: [...]}` or `{name: {...}}` at the top level; those are read as
    /// switches.
    static func decodeState(_ data: Data) -> State {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return State(profiles: [:]) }
        guard let profiles = o["profiles"] as? [String: [String: Any]] else {
            let legacy = o.compactMapValues { v -> ProfileState? in
                if let list = v as? [[String: Any]] { return ProfileState(switches: list.map(switchEntry), checked: nil) }
                return (v as? [String: Any]).map { ProfileState(switches: [switchEntry($0)], checked: nil) }
            }
            return State(profiles: legacy)
        }
        return State(
            profiles: profiles.mapValues { v in
                ProfileState(switches: (v["switches"] as? [[String: Any]] ?? []).map(switchEntry),
                             checked: (v["checked"] as? NSNumber)?.doubleValue)
            },
            processes: recorded(o["processes"]),
            sessions: recorded(o["sessions"]),
            unplaced: (o["unplaced"] as? [String: NSNumber] ?? [:]).mapValues(\.doubleValue)
        )
    }

    static func encodeState(_ s: State) -> Data? {
        func entry(_ a: SignedInAccount?) -> [String: Any] {
            guard let a else { return [:] }
            return ["uuid": a.uuid, "email": a.email ?? NSNull()]
        }
        func record(_ r: RecordedSession) -> [String: Any] {
            entry(r.account).merging(["since": r.since, "byLogin": r.byLogin, "replied": r.replied, "at": r.at]) { a, _ in a }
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
        let o: [String: Any] = ["profiles": profiles, "processes": s.processes.mapValues(record),
                                "sessions": s.sessions.mapValues(record), "unplaced": s.unplaced]
        return try? JSONSerialization.data(withJSONObject: o, options: .sortedKeys)
    }

    private static func loadState() -> State {
        (try? Data(contentsOf: stateFile)).map(decodeState) ?? State(profiles: [:])
    }

    private static func saveState(_ s: State) {
        guard let data = encodeState(s) else { return }
        try? FileManager.default.createDirectory(at: Config.stateDir, withIntermediateDirectories: true)
        try? data.write(to: stateFile, options: .atomic)
    }
}
