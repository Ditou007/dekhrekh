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

    // What was seen before, folded with a new read.
    let a2 = SignedInAccount(uuid: "u-2", email: "b@x.io")
    equal(Accounts.update(nil, with: .signedIn(a1), now: 500), Accounts.Seen(account: a1, since: 0),
          "first sighting: existing feeds count")
    let seen1 = Accounts.Seen(account: a1, since: 0)
    equal(Accounts.update(seen1, with: .signedIn(a1), now: 500), seen1, "same account: unchanged")
    equal(Accounts.update(seen1, with: .signedIn(a2), now: 500), Accounts.Seen(account: a2, since: 500),
          "after /login: a new account from now")
    equal(Accounts.update(seen1, with: .unreadable, now: 500), seen1, "an unreadable read keeps the last account")
    equal(Accounts.update(seen1, with: .signedOut, now: 500), Accounts.Seen(account: nil, since: 500), "signed out")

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

    let work = Profile(name: "work", title: "Work", tag: "WRK", claudeDir: URL(fileURLWithPath: "/tmp/w"),
                      launch: "claude", group: "work")
    let alt = Profile(name: "alt", title: "Alt", tag: "ALT", claudeDir: URL(fileURLWithPath: "/tmp/m"),
                      launch: "claude --m", group: "work")
    let other = Profile(name: "other", title: "Other", tag: "OTH", claudeDir: URL(fileURLWithPath: "/tmp/o"),
                        launch: "claude --o", group: "work")
    let shared = SignedInAccount(uuid: "u-1", email: "me@work.io")
    let seen = ["work": Accounts.Seen(account: shared, since: 0), "alt": Accounts.Seen(account: shared, since: 0)]
    let groups = Accounts.groups([work, alt, other], seen: seen)
    equal(groups.map(\.key), ["u-1", "profile:other"], "two profiles on one account make one group")
    equal(groups.map(\.label), ["me@work.io", "Other"], "label is the signed-in email; the title only as a fallback")
    equal(groups[0].tags, "WRK, ALT", "both profiles listed under the account")

    var relogged = seen
    relogged["work"] = Accounts.Seen(account: SignedInAccount(uuid: "u-2", email: "new@work.io"), since: 100)
    equal(Accounts.groups([work, alt, other], seen: relogged).map(\.label), ["new@work.io", "me@work.io", "Other"],
          "after /login the label follows the account")

    func feed(_ profile: String, used: Double, ts: Double, cost: Double) -> StatusFeed {
        let json = """
        {"session_id": "\(UUID().uuidString)", "widget_profile": "\(profile)", "widget_ts": \(ts),
         "cost": {"total_cost_usd": \(cost)},
         "rate_limits": {"five_hour": {"used_percentage": \(used), "resets_at": 4000000000}}}
        """
        return StatusFeed.decode(Data(json.utf8))!
    }
    func feeds(_ list: [StatusFeed]) -> StatusFeeds { Dictionary(uniqueKeysWithValues: list.map { ($0.sessionId, $0) }) }
    let now = Date().timeIntervalSince1970
    let usage = SessionReader.readUsage(
        statusline: feeds([feed("work", used: 54, ts: now - 60, cost: 1), feed("alt", used: 61, ts: now, cost: 2),
                           feed("other", used: 10, ts: now, cost: 4)]),
        accounts: groups, switchedAt: [:])
    equal(usage.count, 2, "one usage line per account")
    equal(usage.first?.account.key, "u-1", "the shared account")
    equal(usage.first?.fiveHour?.usedPercent, 61, "the freshest feed from either profile wins")
    equal(usage.first?.costToday, 3, "cost adds up across the account's profiles")

    // work switched to alt's account 10 minutes ago; an idle session there still holds
    // the old account's limits but redrew its status line a moment ago.
    let afterLogin = SessionReader.readUsage(
        statusline: feeds([feed("work", used: 90, ts: now, cost: 7), feed("alt", used: 40, ts: now - 30, cost: 2)]),
        accounts: groups, switchedAt: ["work": now - 600])
    equal(afterLogin.first?.fiveHour?.usedPercent, 90, "a feed written after the switch counts")
    let stale = SessionReader.readUsage(
        statusline: feeds([feed("work", used: 90, ts: now - 900, cost: 7), feed("alt", used: 40, ts: now - 30, cost: 2)]),
        accounts: groups, switchedAt: ["work": now - 600])
    equal(stale.first?.fiveHour?.usedPercent, 40, "a feed from before the switch is the old account's: left out")
    equal(stale.first?.costToday, 2, "and so is its cost")

    let s = Session(id: "s1", pid: 1, name: "x", peerName: nil, cwd: "/tmp", profile: work, status: .idle,
                    isBackground: false, statusSince: Date(), ctxRemaining: nil)
    equal(Move.targets(for: s, usage: usage, accounts: groups, profiles: [work, alt, other]).map(\.name), ["other"],
          "a profile on the same account is not a move target")
    equal(Move.sameAccount(as: s, accounts: groups, profiles: [work, alt, other]).map(\.name), ["alt"],
          "same-account profiles are named for the refusal")
    equal(Move.used(alt, usage), 61, "a profile's usage is its account's")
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
    equal(Claims.agents(of: sid, running: []).count, 0, "none running: left-over claims are not listed")
    equal(Claims.agents(of: sid).count, 0, "and are removed")
}

print(failures == 0 ? "ok: \(checks) checks passed" : "\(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
