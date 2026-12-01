import Foundation

// A dependency-free test runner: XCTest and Swift Testing are not part of every Command Line Tools
// install, and the app builds without Xcode. `./test.sh` compiles this with Sources/Shared.

var failures = 0
var checks = 0

func check(_ ok: @autoclosure () -> Bool, _ what: String, file: StaticString = #fileID, line: UInt = #line) {
    checks += 1
    if !ok() {
        failures += 1
        print("FAIL \(file):\(line)  \(what)")
    }
}

func equal<T: Equatable>(_ got: T, _ want: T, _ what: String, file: StaticString = #fileID, line: UInt = #line) {
    check(got == want, "\(what): got \(got), want \(want)", file: file, line: line)
}

let profile = Profile(name: "work", title: "Work", tag: "", claudeDir: URL(fileURLWithPath: "/tmp/claude"),
                      launch: "claude", group: "")

func session(_ name: String, id: String = UUID().uuidString, pid: Int32 = 1, cwd: String = "/tmp/x",
             peer: String? = nil) -> Session {
    Session(id: id, pid: pid, name: name, peerName: peer, cwd: cwd, profile: profile, status: .idle,
            isBackground: false, statusSince: Date(), ctxRemaining: nil)
}

// MARK: Shell

do {
    let r = Shell.run("/bin/echo", ["hello"])
    equal(r?.text, "hello", "echo output")
    equal(r?.ok, true, "echo exit status")

    // More than a pipe buffer (64 KB): the old read-after-wait pattern deadlocked here.
    let big = Shell.run("/bin/sh", ["-c", "head -c 500000 /dev/zero"], timeout: 5)
    equal(big?.stdout.count, 500_000, "large output is read in full")

    let started = Date()
    let slow = Shell.run("/bin/sleep", ["5"], timeout: 0.5)
    check(slow == nil, "a command past its timeout returns nil")
    check(Date().timeIntervalSince(started) < 3, "the timeout is enforced")

    // A background grandchild keeps stdout open after the child exits; the call must not wait for it.
    let bgStart = Date()
    let bg = Shell.run("/bin/sh", ["-c", "sleep 6 & echo hi"], timeout: 2)
    equal(bg?.text, "hi", "output before the child exits is kept")
    check(Date().timeIntervalSince(bgStart) < 3, "a grandchild holding the pipe does not stall the call")

    let stubborn = Date()
    check(Shell.run("/bin/sh", ["-c", "trap '' TERM; sleep 6"], timeout: 0.5) == nil, "a child ignoring SIGTERM times out")
    check(Date().timeIntervalSince(stubborn) < 3, "and is killed")

    check(Shell.run("/nonexistent/gh", ["api", "user"]) == nil, "a missing binary returns nil instead of hanging")
    equal(Shell.run("/usr/bin/false", [])?.ok, false, "non-zero exit is reported")

    for s in ["plain", "it's", "a b", "$(rm -rf /)", "[1m]", "\"q\""] {
        equal(Shell.run("/bin/sh", ["-c", "printf %s " + Shell.quote(s)])?.text, s, "quote round-trips \(s)")
    }
}

// MARK: Config

equal(UserConfig.repoName("cli/cli"), "cli", "owner/name")
equal(UserConfig.repoName("Homebrew/homebrew-core.git"), "homebrew-core.git", "dots and dashes")
equal(UserConfig.repoName("/"), nil, "empty parts")
equal(UserConfig.repoName("a/b/c"), nil, "three parts")
equal(UserConfig.repoName("bad name/x"), nil, "space")
equal(UserConfig.repoName("noslash"), nil, "no slash")

// MARK: Questions

equal(Questions.question(in: "Done. Should I open the PR?"), "Should I open the PR?", "trailing question")
equal(Questions.question(in: "All tests pass."), nil, "no question")
equal(Questions.question(in: "Why did it fail? Because the cache was stale. " + String(repeating: "More detail. ", count: 20)),
      nil, "a question followed by a long answer is rhetorical")

// MARK: Transcript

check(TranscriptReader.isHumanPrompt("fix the build"), "typed prompt")
check(TranscriptReader.isHumanPrompt("<pasted_content>log</pasted_content>"), "a paste is the user's")
check(!TranscriptReader.isHumanPrompt("<system-reminder>x</system-reminder>"), "harness wrapper")
check(!TranscriptReader.isHumanPrompt("Another Claude session sent a message: hi"), "relayed message")
check(!TranscriptReader.isHumanPrompt("   "), "blank")

// MARK: Usage forecast

do {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let resets = now.addingTimeInterval(3 * 3600)
    let sample = UsageHistory.Sample(account: "work", window: UsageWindow.fiveHour.rawValue,
                                     resetsAt: resets.timeIntervalSince1970, used: 60,
                                     at: now.timeIntervalSince1970 - 1200)
    // 10 points in 20 minutes; 30 points left: one hour.
    let eta = UsageHistory.limitETA(account: "work", window: .fiveHour,
                                    current: RateWindow(usedPercent: 70, resetsAt: resets), samples: [sample], now: now)
    equal(eta.map { Int($0.timeIntervalSince(now)) }, 3600, "linear forecast")

    let early = UsageHistory.limitETA(account: "work", window: .fiveHour,
                                      current: RateWindow(usedPercent: 40, resetsAt: resets), samples: [sample], now: now)
    check(early == nil, "no forecast below half used")

    let soonReset = now.addingTimeInterval(1800)
    let resetFirst = UsageHistory.limitETA(
        account: "work", window: .fiveHour, current: RateWindow(usedPercent: 70, resetsAt: soonReset),
        samples: [UsageHistory.Sample(account: "work", window: "5h", resetsAt: soonReset.timeIntervalSince1970,
                                      used: 60, at: now.timeIntervalSince1970 - 1200)],
        now: now)
    check(resetFirst == nil, "no forecast when the window resets first")
}

// MARK: Pull requests

equal(PRState.of(mine: false, draft: false, checks: nil, reviewDecision: nil, reviewRequested: true),
      .reviewRequested, "review asked of me")
equal(PRState.of(mine: false, draft: false, checks: "FAILURE", reviewDecision: nil, reviewRequested: false),
      nil, "someone else's PR without a request")
equal(PRState.of(mine: true, draft: true, checks: "FAILURE", reviewDecision: nil, reviewRequested: false),
      .draft, "a draft stays a draft")
equal(PRState.of(mine: true, draft: false, checks: "ERROR", reviewDecision: "APPROVED", reviewRequested: false),
      .failing, "failing checks beat approval")
equal(PRState.of(mine: true, draft: false, checks: "PENDING", reviewDecision: nil, reviewRequested: false),
      .checksRunning, "checks running")
equal(PRState.of(mine: true, draft: false, checks: "SUCCESS", reviewDecision: "APPROVED", reviewRequested: false),
      .readyToMerge, "approved and green")
equal(PRState.of(mine: true, draft: false, checks: "SUCCESS", reviewDecision: "CHANGES_REQUESTED", reviewRequested: false),
      .changesRequested, "changes requested")
equal(PRState.of(mine: true, draft: false, checks: nil, reviewDecision: nil, reviewRequested: false),
      .awaitingReview, "no decision yet")

// MARK: CI summary

do {
    let repo = RepoWatch(label: "app", fullName: "o/app", configuredUser: "me", actors: [], branches: [])
    func run(_ id: Int, _ name: String, branch: String, conclusion: String?, status: String = "completed",
             event: String = "push") -> [String: Any] {
        ["id": id, "name": name, "head_branch": branch, "status": status, "conclusion": conclusion ?? NSNull(),
         "event": event, "html_url": "https://github.com/o/app/actions/runs/\(id)",
         "created_at": "2026-11-27T10:00:00Z", "updated_at": "2026-11-27T10:05:00Z", "actor": ["login": "me"]]
    }
    // Newest first, as GitHub returns them.
    let runs = [
        run(5, "test", branch: "main", conclusion: "success"),
        run(4, "test", branch: "main", conclusion: "failure"),
        run(3, "lint", branch: "main", conclusion: "failure"),
        run(2, "test", branch: "old-pr", conclusion: "failure"),
        run(1, "nightly", branch: "main", conclusion: "timed_out", event: "schedule"),
        run(6, "test", branch: "feature", conclusion: nil, status: "in_progress"),
        run(7, "test", branch: "next", conclusion: nil, status: "queued"),
    ]
    let ci = CIClient().summarise(repo: repo, runs: runs, live: ["main", "feature", "next"])
    equal(ci.failures.map(\.id).sorted(), [1, 3], "only the latest run per workflow and branch, on live branches")
    equal(ci.failures.first { $0.id == 1 }?.scheduled, true, "nightly runs are marked scheduled")
    equal(ci.running, 1, "running")
    equal(ci.queued, 1, "queued")

    let unknownBranches = CIClient().summarise(repo: repo, runs: runs, live: nil)
    equal(unknownBranches.failures.map(\.id).sorted(), [1, 2, 3], "nothing hidden when branches are unknown")
}

// MARK: Status feed

do {
    let json = """
    {"session_id":"abc","session_name":"web","transcript_path":"/tmp/t.jsonl",
     "context_window":{"remaining_percentage":42},
     "rate_limits":{"five_hour":{"used_percentage":71.5,"resets_at":1800000000},"seven_day":{"used_percentage":12}},
     "cost":{"total_cost_usd":3.25},"model":{"id":"claude-opus-5-5"},"effort":{"level":"high"},
     "widget_profile":"work","widget_ts":1799990000,"unknown_field":true}
    """
    let feed = StatusFeed.decode(Data(json.utf8))
    equal(feed?.sessionId, "abc", "session id")
    equal(feed?.contextWindow?.remainingPercentage, 42, "an integer decodes as Double")
    equal(feed?.rateLimits?.fiveHour?.rateWindow?.usedPercent, 71.5, "five-hour window")
    check(feed?.rateLimits?.sevenDay?.rateWindow == nil, "a window without resets_at is dropped")
    equal(feed?.model?.id, "claude-opus-5-5", "model")
    equal(feed?.widgetProfile, "work", "profile added by the feed")
    check(StatusFeed.decode(Data("{}".utf8)) == nil, "no session id, no feed")
    let odd = StatusFeed.decode(Data(#"{"session_id":"x","effort":"high","model":"opus","rate_limits":[],"session_name":"n"}"#.utf8))
    equal(odd?.sessionName, "n", "an unexpected shape in one field keeps the rest")
    check(odd?.effort == nil && odd?.rateLimits == nil, "and reads that field as nil")
}

// MARK: Session matching

do {
    let web = session("web", id: "aaaa1111", pid: 101, cwd: "/src/web")
    let admin = session("web-admin", id: "bbbb2222", pid: 102, cwd: "/src/admin", peer: "admin-peer")
    let all = [web, admin]
    equal(SessionReader.match("web", in: all).map(\.id), ["aaaa1111"], "an exact name wins over a substring")
    equal(SessionReader.match("adm", in: all).map(\.id), ["bbbb2222"], "name part")
    equal(SessionReader.match("bbbb", in: all).map(\.id), ["bbbb2222"], "id prefix")
    equal(SessionReader.match("101", in: all).map(\.id), ["aaaa1111"], "pid")
    equal(SessionReader.match("admin", in: all).map(\.id), ["bbbb2222"], "folder name")
    equal(SessionReader.match("nothing", in: all).count, 0, "no match")
}

// MARK: Handoff relay

do {
    let file = "/tmp/handoffs/aaaa1111-20261130T100000Z.md"
    equal(Handoff.relayPath(handoff: file, index: 2), "/tmp/handoffs/aaaa1111-20261130T100000Z-relay-2.md",
          "relay reports sit next to the handoff, numbered")

    let plain = Handoff.request(path: file, newName: "web (cont.)", subagents: [])
    check(plain.hasSuffix("Write only that file, then stop."), "no subagents: just write the file")
    check(!plain.contains("relay"), "no subagents: no relay instructions")

    let relay = Handoff.request(path: file, newName: "web (cont.)", subagents: ["Build API", "Fix tests"])
    check(relay.contains("2 subagents still running (Build API; Fix tests)"), "relay names the running subagents")
    check(relay.contains("In flight, do not touch"), "relay asks for the in-flight list")
    check(relay.contains("-relay-<n>.md"), "relay writes full reports to files")
    check(relay.contains("at most three lines"), "relay sends short summaries")
    check(relay.contains("\"web (cont.)\""), "relay names the new session")
    check(relay.hasSuffix("end your turn with the line \"\(Handoff.relayDoneLine)\" and do nothing else."),
          "relay ends with the done line")
}

// MARK: Accounts

do {
    let a1 = SignedInAccount(uuid: "u-1", email: "a@x.io")
    equal(Accounts.parse(Data(#"{"oauthAccount": {"emailAddress": "a@x.io", "accountUuid": "u-1"}, "other": 1}"#.utf8)),
          .signedIn(a1), "email and uuid")
    equal(Accounts.parse(Data(#"{"oauthAccount": {"emailAddress": "a@x.io"}}"#.utf8)),
          .signedIn(SignedInAccount(uuid: "a@x.io", email: "a@x.io")), "no uuid: the email keys the account")
    equal(Accounts.parse(Data(#"{"numStartups": 3}"#.utf8)), .signedOut, "no oauthAccount: signed out")
    equal(Accounts.parse(Data(#"{"numStartups": 3, "oauth"#.utf8)), .unreadable, "caught mid-write")

    // A profile's history of switches.
    let a2 = SignedInAccount(uuid: "u-2", email: "b@x.io")
    let empty = Accounts.ProfileState(switches: [], checked: nil)
    let first = Accounts.update(empty, with: .signedIn(a1), now: 500)
    equal(first.switches, [AccountSwitch(account: a1, since: 0)], "first sighting: counts from the start")
    equal(Accounts.update(first, with: .signedIn(a1), now: 510).checked, 500, "an unchanged read within 30 s is not re-saved")
    let later = Accounts.update(first, with: .signedIn(a1), now: 600)
    equal(later.checked, 600, "and is after that")
    let switched = Accounts.update(later, with: .signedIn(a2), now: 700)
    equal(switched.switches.last, AccountSwitch(account: a2, since: 700, after: 600),
          "a switch is placed between the last read and this one")
    equal(Accounts.update(switched, with: .unreadable, now: 800), switched, "an unreadable read changes nothing")
    equal(Accounts.update(switched, with: .signedOut, now: 800).switches.last?.account, nil, "signed out")
    let long = (1...30).reduce(first) { st, i in
        Accounts.update(st, with: .signedIn(SignedInAccount(uuid: "u-\(i % 2 + 1)", email: nil)), now: Double(1000 + i * 60))
    }
    equal(long.switches.count, Accounts.maxHistory, "history is capped")

    // Which account a session runs on. The switch to a2 was seen at 1000, the last read before it at 990.
    let history = [AccountSwitch(account: a1, since: 0), AccountSwitch(account: a2, since: 1000, after: 990)]
    equal(Accounts.place(startedAt: 500, logins: [], history: history)?.account, a1, "started before the switch: keeps the old account")
    equal(Accounts.place(startedAt: 1500, logins: [], history: history)?.account, a2, "started after it: the new one")
    equal(Accounts.place(startedAt: 500, logins: [995], history: history)?.account, a2, "its own /login caused the switch")
    equal(Accounts.place(startedAt: 500, logins: [600], history: history)?.account, a1,
          "a /login to the account it had, before someone else's switch, keeps it")
    equal(Accounts.place(startedAt: 1500, logins: [100], history: history)?.account, a2, "logins before the start do not count")
    equal(Accounts.place(startedAt: 500, logins: [], history: [])?.account, nil, "no history: unknown")

    // Nothing was watching from 10:00 to 10:30 (36000 to 37800); B logged in to a2 at 10:00, C started at 10:05.
    let late = [AccountSwitch(account: a1, since: 0), AccountSwitch(account: a2, since: 37800, after: 36000)]
    equal(Accounts.place(startedAt: 30000, logins: [36010], history: late)?.account, a2,
          "a login inside an unobserved switch is that switch, however late it was seen")
    equal(Accounts.place(startedAt: 36300, logins: [], history: late)?.account, nil,
          "a session started while the switch was unobserved is unknown, not pinned to the old account")
    equal(Accounts.place(startedAt: 30000, logins: [], history: late)?.account, a1, "one started before it keeps the old account")

    // Of two logins inside one unobserved switch, only the later one took it.
    equal(Accounts.place(startedAt: 30000, logins: [36100], history: late, profileLogins: [36100, 37000])?.account, nil,
          "an earlier login inside an unobserved switch is unknown: another session's later login took it")
    equal(Accounts.place(startedAt: 30000, logins: [37000], history: late, profileLogins: [36100, 37000])?.account, a2,
          "the last login in it is that switch")
    equal(Accounts.place(startedAt: 500, logins: [995], history: history)?.since, 995, "a login placement starts at the login")

    // /clear: the process keeps its account although the new transcript has no login in it.
    let proc = Session(id: "after-clear", pid: 42, name: "p", peerName: nil, cwd: "/tmp", profile: profile, status: .idle,
                       isBackground: false, statusSince: Date(), ctxRemaining: nil, startedAt: Date(timeIntervalSince1970: 500))
    let rec = Accounts.RecordedSession(account: a2, since: 995, byLogin: true, replied: true, at: 1000)
    equal(Accounts.place(proc, started: 500, history: history, recorded: rec,
                         facts: Accounts.TranscriptFacts(logins: [], first: 1200, lastReply: 1300), profileLogins: [])?.account,
          a2, "after /clear a session keeps the account recorded for its process")
    equal(Accounts.place(proc, started: 500, history: history, recorded: nil,
                         facts: Accounts.TranscriptFacts(logins: [], first: 1200, lastReply: 1300), profileLogins: [])?.account,
          nil, "with nothing recorded and a transcript that starts after the process: unknown")
    equal(Accounts.place(proc, started: 500, history: history, recorded: nil,
                         facts: Accounts.TranscriptFacts(logins: [], first: 501, lastReply: 1300), profileLogins: [])?.account,
          a1, "with a transcript back to the start and no login in it: the start's account")

    // The state file, including the formats earlier builds wrote.
    let state = Accounts.State(profiles: ["p": Accounts.ProfileState(switches: late, checked: 37800)],
                               processes: ["42@500000": rec], sessions: ["s": rec])
    equal(Accounts.decodeState(Accounts.encodeState(state)!), state, "the state file round-trips")
    equal(Accounts.decodeState(Data(#"{"p": {"uuid": "u-1", "email": "a@x.io", "since": 0}}"#.utf8)).profiles["p"]?.switches,
          [AccountSwitch(account: a1, since: 0)], "the first version's one entry per profile")
    equal(Accounts.decodeState(Data(#"{"p": [{"uuid": "u-1", "email": "a@x.io", "since": 0}]}"#.utf8)).profiles["p"]?.switches,
          [AccountSwitch(account: a1, since: 0)], "the second version's list per profile")
    equal(Accounts.decodeState(Data(#"{"profiles": {}, "sessions": {"s": {"uuid": "u-1", "at": 5}}}"#.utf8)).sessions["s"]?.replied,
          true, "the third version's session entries")

    // Recorded placements.
    let placed = Accounts.Placement(account: a1, since: 500, byLogin: false)
    let remembered = Accounts.remember(["s": (placed, true)], in: [:], now: 1000)
    equal(remembered["s"]?.account, a1, "a live session's account is recorded")
    equal(Accounts.remember(["s": (placed, true)], in: remembered, now: 2000), remembered, "unchanged: not rewritten every poll")
    equal(Accounts.remember(["s": (placed, false)], in: remembered, now: 2000)["s"]?.replied, false, "a change is")
    equal(Accounts.remember([:], in: remembered, now: 1000 + Accounts.keepSessionsFor + 1).count, 0, "dropped after a week")

    // Only the record /login writes counts as a login.
    func line(_ o: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: .withoutEscapingSlashes), as: UTF8.self) }
    let stdout = "<local-command-stdout>Login successful</local-command-stdout>"
    let transcript = [
        line(["type": "system", "subtype": "local_command", "content": stdout, "timestamp": "2026-12-01T03:38:05.944Z"]),
        line(["type": "user", "message": ["role": "user", "content": stdout], "timestamp": "2026-11-30T16:19:13.566Z"]),
        line(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "content": "grep: " + stdout]]],
              "timestamp": "2026-12-01T06:00:00.000Z"]),
        line(["type": "assistant", "message": ["content": "It printed " + stdout], "timestamp": "2026-12-01T06:01:00.000Z"]),
    ].joined(separator: "\n")
    equal(Accounts.loginTimes(in: Data(transcript.utf8)).map(Int.init), [1796096285, 1796055553],
          "the /login records, not the same words in a tool result or a reply")
    let tf = Accounts.facts(in: Data(transcript.utf8))
    equal(tf.first.map(Int.init), 1796096285, "the first record's time")
    equal(tf.lastReply.map(Int.init), 1796104860, "the latest reply's time")
    let errorReply = line(["type": "assistant", "isApiErrorMessage": true,
                           "message": ["model": "<synthetic>", "content": "You've hit your limit"],
                           "timestamp": "2026-12-01T07:00:00.000Z"])
    equal(Accounts.facts(in: Data((transcript + "\n" + errorReply).utf8)).lastReply.map(Int.init), 1796104860,
          "an error written in the assistant's place is not a reply")

    // Where .claude.json lives.
    let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("acct-\(UUID().uuidString)")
    let dotClaude = home.appendingPathComponent(".claude")
    try! FileManager.default.createDirectory(at: dotClaude, withIntermediateDirectories: true)
    let beside = home.appendingPathComponent(".claude.json")
    let inside = dotClaude.appendingPathComponent(".claude.json")
    equal(Accounts.configFile(claudeDir: URL(fileURLWithPath: "/tmp/claude"), home: home).path, "/tmp/claude/.claude.json",
          "CLAUDE_CONFIG_DIR keeps it inside")
    try! Data("{}".utf8).write(to: beside)
    equal(Accounts.configFile(claudeDir: dotClaude, home: home), beside, "~/.claude: the file in the home folder")
    try! Data("{}".utf8).write(to: inside)
    try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: inside.path)
    equal(Accounts.configFile(claudeDir: dotClaude, home: home), beside, "a leftover file inside ~/.claude is ignored")
    try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(3600)], ofItemAtPath: inside.path)
    equal(Accounts.configFile(claudeDir: dotClaude, home: home), inside, "unless it is the one written last")
    try? FileManager.default.removeItem(at: home)

    func prof(_ name: String, tag: String = "", group: String = "g") -> Profile {
        // No title in the config: the name stands in, as UserConfig does.
        Profile(name: name, title: name, tag: tag, claudeDir: URL(fileURLWithPath: "/tmp/\(name)"), launch: "claude", group: group)
    }
    func sess(_ id: String, _ p: Profile) -> Session {
        Session(id: id, pid: 1, name: id, peerName: nil, cwd: "/tmp", profile: p, status: .idle,
                isBackground: false, statusSince: Date(), ctxRemaining: nil, startedAt: Date())
    }
    func feed(_ sid: String, _ profile: String, used: Double, ts: Double, cost: Double = 1) -> StatusFeed {
        let json = """
        {"session_id": "\(sid)", "widget_profile": "\(profile)", "widget_ts": \(ts),
         "cost": {"total_cost_usd": \(cost)},
         "rate_limits": {"five_hour": {"used_percentage": \(used), "resets_at": 4000000000}}}
        """
        return StatusFeed.decode(Data(json.utf8))!
    }
    func feeds(_ list: [StatusFeed]) -> StatusFeeds { Dictionary(uniqueKeysWithValues: list.map { ($0.sessionId, $0) }) }
    let now = Date().timeIntervalSince1970
    let one = SignedInAccount(uuid: "u-one", email: "one@x.io")
    let two = SignedInAccount(uuid: "u-two", email: "two@x.io")

    // Two sessions in one profile on different accounts: s1 started before a /login elsewhere in the
    // profile moved its file to `two`.
    let p = prof("default")
    let s1 = sess("s1", p), s2 = sess("s2", p)
    let split = Accounts.map(profiles: [p], histories: ["default": [AccountSwitch(account: one, since: 0),
                                                                    AccountSwitch(account: two, since: now - 60)]],
                             sessions: [s1, s2], sessionAccounts: ["s1": one, "s2": two])
    equal(split.groups.map(\.label), ["two@x.io", "one@x.io"], "each account a session runs on gets a line")
    equal(split.label(of: s1), "one@x.io", "the session keeps its own account")
    equal(split.label(of: p), "two@x.io", "the profile's file names the newest sign-in")
    equal(split.splitProfiles.map(\.accounts), [2], "the profile is flagged as split")
    check(AccountMap.splitNote(p, 2).hasPrefix("default: 2 accounts in this profile"), "and says so, by name when there is no tag")
    let splitUsage = SessionReader.readUsage(
        statusline: feeds([feed("s1", "default", used: 70, ts: now), feed("s2", "default", used: 10, ts: now - 5)]),
        accounts: split)
    equal(splitUsage.map(\.account.label), ["two@x.io", "one@x.io"], "usage per account")
    equal(splitUsage.map { $0.fiveHour?.usedPercent }, [10, 70], "each session's limits under its own account")
    let ended = SessionReader.readUsage(statusline: feeds([feed("gone", "default", used: 55, ts: now - 600)]), accounts: split)
    equal(ended.first?.account.label, "one@x.io", "an ended session never seen running: its profile's account at the time")
    // Session A stayed on `one` after the switch, wrote its last feed, and ended.
    var afterEnd = split
    afterEnd.ended = ["a": Accounts.RecordedSession(account: one, since: 0, byLogin: false, replied: true, at: now)]
    let endedOnOld = SessionReader.readUsage(statusline: feeds([feed("a", "default", used: 66, ts: now)]), accounts: afterEnd)
    equal(endedOnOld.first?.account.label, "one@x.io", "an ended session's feed stays with the account recorded while it ran")
    afterEnd.ended["a"] = Accounts.RecordedSession(account: two, since: now - 10, byLogin: true, replied: false, at: now)
    check(SessionReader.readUsage(statusline: feeds([feed("a", "default", used: 96, ts: now)]), accounts: afterEnd).isEmpty,
          "an ended session that had no reply after its /login: its feed is the old account's, so it is left out")

    // Session s1 just ran /login to `two` and has not had a reply: its feed still holds `one`'s 96%.
    var justLoggedIn = split
    justLoggedIn.unconfirmed = ["s2"]
    let pending = SessionReader.readUsage(statusline: feeds([feed("s2", "default", used: 96, ts: now)]), accounts: justLoggedIn)
    check(pending.isEmpty, "a feed from before the first reply on the new account is not counted under it")

    // Two profiles on one account.
    let w = prof("work", tag: "WRK"), alt = prof("alt", tag: "ALT"), other = prof("other", tag: "OTH")
    let shared = Accounts.map(profiles: [w, alt, other],
                              histories: ["work": [AccountSwitch(account: one, since: 0)],
                                          "alt": [AccountSwitch(account: one, since: 0)],
                                          "other": [AccountSwitch(account: two, since: 0)]],
                              sessions: [], sessionAccounts: [:])
    equal(shared.groups.map(\.label), ["one@x.io", "two@x.io"], "two profiles on one account share a line")
    equal(shared.groups[0].tags, "WRK, ALT", "both profiles listed under it")
    check(shared.splitProfiles.isEmpty, "nothing is split")
    let sharedUsage = SessionReader.readUsage(
        statusline: feeds([feed("a", "work", used: 54, ts: now - 60, cost: 1), feed("b", "alt", used: 61, ts: now, cost: 2)]),
        accounts: shared)
    equal(sharedUsage.first?.fiveHour?.usedPercent, 61, "the freshest feed from either profile wins")
    equal(sharedUsage.first?.costToday, 3, "cost adds up across the account's profiles")

    // A profile with no oauthAccount.
    let none = Accounts.map(profiles: [prof("bare")], histories: ["bare": [AccountSwitch(account: nil, since: 0)]],
                            sessions: [], sessionAccounts: [:])
    equal(none.groups.map(\.key), ["profile:bare"], "keyed by the profile")
    equal(none.groups.map(\.label), ["bare"], "labelled with its title, which defaults to its name")

    // Move and handoff go by the session's account.
    let ws = sess("ws", w)
    let mixed = Accounts.map(profiles: [w, alt, other],
                             histories: ["work": [AccountSwitch(account: two, since: 0)],
                                         "alt": [AccountSwitch(account: one, since: 0)],
                                         "other": [AccountSwitch(account: two, since: 0)]],
                             sessions: [ws], sessionAccounts: ["ws": one])
    let usageAB = SessionReader.readUsage(statusline: feeds([feed("ws", "work", used: 90, ts: now)]), accounts: mixed)
    equal(Move.targets(for: ws, usage: usageAB, accounts: mixed, profiles: [w, alt, other]).map(\.name), ["other"],
          "a profile whose sign-in is the session's own account is not a target")
    equal(Move.sameAccount(as: ws, accounts: mixed, profiles: [w, alt, other]).map(\.name), ["alt"], "named for the refusal")
    equal(Move.used(mixed.key(of: ws), usageAB), 90, "headroom is the session's account's")
    check(Move.handoffNote(for: ws, usage: usageAB, accounts: mixed)?.contains("starts on two@x.io") == true,
          "handoff warns that the new session lands on the profile's other account")
    check(Move.handoffNote(for: sess("as", alt), usage: usageAB, accounts: mixed) == nil, "no note when they match")
}

// MARK: Accounts, end to end

do {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("e2e-\(UUID().uuidString)")
    let fm = FileManager.default
    let now = Date().timeIntervalSince1970
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let tag = UUID().uuidString.prefix(8)
    let x = SignedInAccount(uuid: "x-\(tag)", email: "x@e2e.io")
    let y = SignedInAccount(uuid: "y-\(tag)", email: "y@e2e.io")

    func profile(_ name: String, on a: SignedInAccount) -> Profile {
        let dir = root.appendingPathComponent(name)
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = Profile(name: "\(name)-\(tag)", title: name, tag: "", claudeDir: dir, launch: "claude", group: "")
        signIn(p, a)
        return p
    }
    func signIn(_ p: Profile, _ a: SignedInAccount) {
        let json = #"{"oauthAccount": {"accountUuid": "\#(a.uuid)", "emailAddress": "\#(a.email!)"}}"#
        try! Data(json.utf8).write(to: p.claudeDir.appendingPathComponent(".claude.json"))
    }
    func append(_ t: URL, _ o: [String: Any]) {
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: o, options: .withoutEscapingSlashes), as: UTF8.self) + "\n"
        if !fm.fileExists(atPath: t.path) { fm.createFile(atPath: t.path, contents: nil) }
        let h = try! FileHandle(forWritingTo: t)
        h.seekToEndOfFile()
        h.write(Data(line.utf8))
        h.closeFile()
    }
    func at(_ t: Double) -> String { iso.string(from: Date(timeIntervalSince1970: t)) }
    let login = "<local-command-stdout>Login successful</local-command-stdout>"
    func session(_ id: String, _ p: Profile, pid: Int32, started: Double) -> Session {
        Session(id: id, pid: pid, name: id, peerName: nil, cwd: "/tmp", profile: p, status: .idle, isBackground: false,
                statusSince: Date(), ctxRemaining: nil, startedAt: Date(timeIntervalSince1970: started))
    }
    func feedFor(_ s: Session, transcript: URL, used: Double) -> StatusFeeds {
        let json = """
        {"session_id": "\(s.id)", "transcript_path": "\(transcript.path)", "widget_profile": "\(s.profile.name)",
         "widget_ts": \(Date().timeIntervalSince1970), "rate_limits": {"five_hour": {"used_percentage": \(used), "resets_at": 4000000000}}}
        """
        return [s.id: StatusFeed.decode(Data(json.utf8))!]
    }
    let stateFile = Config.stateDir.appendingPathComponent("accounts.json")
    func seed(_ edit: (inout Accounts.State) -> Void) {
        var st = (try? Data(contentsOf: stateFile)).map(Accounts.decodeState) ?? Accounts.State(profiles: [:])
        edit(&st)
        try! fm.createDirectory(at: Config.stateDir, withIntermediateDirectories: true)
        try! Accounts.encodeState(st)!.write(to: stateFile)
    }
    func used(_ st: StatusFeeds, _ m: AccountMap) -> [Double?] { SessionReader.readUsage(statusline: st, accounts: m).map { $0.fiveHour?.usedPercent } }

    // A session runs /login, gets a reply, and then the panel keeps polling.
    let p = profile("login", on: x)
    let t = root.appendingPathComponent("s.jsonl")
    append(t, ["type": "user", "message": ["content": "hi"], "timestamp": at(now - 1000)])
    let s = session("e2e-s-\(tag)", p, pid: 999_001, started: now - 1000)
    let st = feedFor(s, transcript: t, used: 55)
    equal(Accounts.map(profiles: [p], sessions: [s], statusline: st).label(of: s), "x@e2e.io", "starts on the profile's account")
    append(t, ["type": "system", "subtype": "local_command", "content": login, "timestamp": at(now)])
    signIn(p, y)
    let afterLogin = Accounts.map(profiles: [p], sessions: [s], statusline: st)
    equal(afterLogin.label(of: s), "y@e2e.io", "its /login moves it")
    equal(used(st, afterLogin), [], "no reply yet: its feed is still the old account's")
    append(t, ["type": "assistant", "message": ["content": "ok"], "timestamp": at(now + 1)])
    equal(used(st, Accounts.map(profiles: [p], sessions: [s], statusline: st)), [55], "after the reply it counts")
    let saved = try? Data(contentsOf: stateFile)
    let polls = (0..<3).map { _ in used(st, Accounts.map(profiles: [p], sessions: [s], statusline: st)) }
    equal(polls, [[55], [55], [55]], "steady polling gives the same answer every time")
    equal(try? Data(contentsOf: stateFile), saved, "and does not rewrite the state file")

    // Profile on y; session b stayed on x and was recorded long ago; now b runs /login to y, which
    // changes nothing in .claude.json.
    let q = profile("stay", on: y)
    let tb = root.appendingPathComponent("b.jsonl")
    let b = session("e2e-b-\(tag)", q, pid: 999_002, started: now - 4000)
    seed { st in
        st.profiles[q.name] = Accounts.ProfileState(
            switches: [AccountSwitch(account: x, since: 0), AccountSwitch(account: y, since: now - 3000, after: now - 3001)],
            checked: now)
        st.processes[Accounts.processKey(b)!] = Accounts.RecordedSession(account: x, since: now - 4000, byLogin: false,
                                                                          replied: true, at: now)
    }
    append(tb, ["type": "user", "message": ["content": "hi"], "timestamp": at(now - 4000)])
    append(tb, ["type": "system", "subtype": "local_command", "content": login, "timestamp": at(now - 10)])
    append(tb, ["type": "assistant", "message": ["content": "ok"], "timestamp": at(now - 5)])
    let stb = feedFor(b, transcript: tb, used: 40)
    let mb = Accounts.map(profiles: [q], sessions: [b], statusline: stb)
    equal(mb.label(of: b), "y@e2e.io", "a /login to the profile's own account is seen, however old the record")
    equal(used(stb, mb), [40], "and its limits count there")
    check(mb.splitProfiles.isEmpty, "the profile is no longer split")

    // Dekhrekh was not running from now-1000 to now-100, while the profile moved from x to y; c
    // started in that gap.
    let r = profile("gap", on: y)
    let tc = root.appendingPathComponent("c.jsonl")
    let c = session("e2e-c-\(tag)", r, pid: 999_003, started: now - 500)
    seed { st in
        st.profiles[r.name] = Accounts.ProfileState(
            switches: [AccountSwitch(account: x, since: 0), AccountSwitch(account: y, since: now - 100, after: now - 1000)],
            checked: now - 100)
    }
    append(tc, ["type": "user", "message": ["content": "hi"], "timestamp": at(now - 500)])
    let stc = feedFor(c, transcript: tc, used: 88)
    let mc = Accounts.map(profiles: [r], sessions: [c], statusline: stc)
    equal(mc.label(of: c), "y@e2e.io", "a session that cannot be placed keeps the profile's label")
    equal(used(stc, mc), [], "but its limits are not counted under the profile's account")
    let mcEnded = Accounts.map(profiles: [r], sessions: [], statusline: stc)
    equal(used(stc, mcEnded), [], "nor after it has ended")

    // A feed written while a switch went unobserved, by a session never seen running.
    let gapJSON = """
    {"session_id": "e2e-never-\(tag)", "widget_profile": "\(r.name)", "widget_ts": \(now - 400),
     "rate_limits": {"five_hour": {"used_percentage": 4, "resets_at": 4000000000}}}
    """
    equal(mcEnded.key(of: StatusFeed.decode(Data(gapJSON.utf8))!), nil,
          "a feed from inside an unobserved switch is not given to either account")

    try? fm.removeItem(at: root)
}

// MARK: Claims

do {
    func parse(_ args: [String]) -> ClaimArgs? { if case .success(let a) = ClaimArgs.parse(args) { return a }; return nil }
    equal(parse(["mac-widget:", "main"])?.note, "mac-widget: main", "a plain claim")
    equal(parse(["--as", "builder-1", "api work"]), ClaimArgs(note: "api work", agent: "builder-1"), "--as <name>")
    equal(parse(["--as=builder 1", "x"])?.agent, "builder-1", "--as=<name>, unsafe characters replaced")
    equal(parse(["--as", "probe", "--clear"]), ClaimArgs(clear: true, agent: "probe"), "clear a subagent's claim")
    equal(parse(["--session", "--clear"]), ClaimArgs(clear: true, session: true), "clear the session's own claim")
    equal(parse([]), nil, "no note")
    equal(parse(["--as"]), nil, "--as with no name")
    equal(parse(["--as", "../..", "x"]), nil, "--as with no usable characters")
    equal(parse(["--as", "--clear"]), nil, "--as does not take a flag as its name")
    equal(parse(["--sesion", "x"]), nil, "a mistyped option is refused, not dropped")
    equal(parse(["--as", "Builder", "x"])?.agent, "builder", "names are lower case")
    equal(parse(["--as", "a", "--session", "x"]), nil, "--as and --session together")

    let busy = [RunningSubagent(agentId: "a1", description: "Build API", lastActive: Date())]
    check(ambiguousClaim(parse(["x"])!, runningSubagents: busy) != nil, "a plain claim is refused while subagents run")
    check(ambiguousClaim(parse(["--clear"])!, runningSubagents: busy) != nil, "and so is a plain --clear")
    check(ambiguousClaim(parse(["x"])!, runningSubagents: []) == nil, "a plain claim works with no subagents")
    check(ambiguousClaim(parse(["--as", "b", "x"])!, runningSubagents: busy) == nil, "--as works while subagents run")
    check(ambiguousClaim(parse(["--session", "x"])!, runningSubagents: busy) == nil, "--session works while subagents run")

    let sid = "test-\(UUID().uuidString)"
    try! Claims.write(Claim(sessionId: sid, note: "parent", cwd: "/tmp", branch: "main", at: Date()))
    try! Claims.write(Claim(sessionId: sid, agent: "b1", note: "child one", cwd: "/tmp", branch: nil, at: Date()))
    try! Claims.write(Claim(sessionId: sid, agent: "b2", note: "child two", cwd: "/tmp", branch: nil, at: Date().addingTimeInterval(1)))
    equal(Claims.read(for: sid)?.note, "parent", "a subagent's claim leaves the session's alone")
    equal(Claims.agents(of: sid).map(\.note), ["child one", "child two"], "subagent claims listed under the session")
    Claims.clear(sid, agent: "b1")
    equal(Claims.read(for: sid)?.note, "parent", "a subagent's --clear leaves the session's claim")
    equal(Claims.agents(of: sid).map(\.agent), ["b2"], "and only clears its own")
    Claims.clear(sid)
    equal(Claims.read(for: sid)?.note, nil, "the session's own clear")
    equal(Claims.agents(of: sid).count, 1, "leaves its subagents' claims")
    let running = [RunningSubagent(agentId: "a1", description: "b2", lastActive: Date())]
    equal(Claims.agents(of: sid, running: running).count, 1, "listed while subagents run")
    equal(Claims.agents(of: sid, running: nil).count, 1, "subagents unknown (no transcript found): claims kept")
    equal(Claims.agents(of: sid, running: []).count, 0, "none running: left-over claims are not listed")
    equal(Claims.agents(of: sid).count, 0, "and are removed")
}

print(failures == 0 ? "ok: \(checks) checks passed" : "\(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
