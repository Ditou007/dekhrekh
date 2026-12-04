import AppKit
import Combine

enum DisplayMode: String, CaseIterable {
    case widget, desktop, both

    var title: String {
        switch self {
        case .widget: return "Widget"
        case .desktop: return "Desktop (office window)"
        case .both: return "Widget and Desktop"
        }
    }
}

enum Attention: Int, Comparable {
    case calm, warn, alert

    static func < (a: Attention, b: Attention) -> Bool { a.rawValue < b.rawValue }
}

@MainActor
final class Store: ObservableObject {
    @Published private(set) var sessions: [Session] = []
    @Published private(set) var waitReasons: [String: WaitReason] = [:]
    @Published private(set) var claims: [String: String] = [:]
    /// Progress or result of a handoff or move started from the panel, per session.
    @Published private(set) var handoffStatus: [String: String] = [:]
    /// Which operation last wrote each status note, so a stale clear-timer leaves a newer one alone.
    private var statusOwner: [String: UUID] = [:]
    private static let statusNoteSeconds: TimeInterval = 120
    /// Session-id prefixes (8 chars) that have already handed off; they get no second button.
    @Published private(set) var handedOff: Set<String> = []
    /// Session-id prefixes that forwarded subagent reports as a relay after handing off.
    @Published private(set) var relayed: Set<String> = []
    /// Idle sessions whose last reply ended with a question for the user.
    @Published private(set) var questions: [String: String] = [:]
    private var knownAsking: Set<String> = []
    /// "<profile> <window> <threshold> <resets_at>" already chimed for; nil until the first read,
    /// so limits already past a threshold at launch do not chime.
    private var crossedLimits: Set<String>?
    private static let limitChimeAt: [Double] = [75, 90]
    @Published private(set) var subagents: [String: [RunningSubagent]] = [:]
    /// What each session is doing (phase and task-list progress), from its transcript.
    @Published private(set) var stages: [String: SessionStage] = [:]
    @Published private(set) var subagentStages: [String: SessionStage] = [:]
    /// How far each session is through your last request, from the best source available.
    @Published private(set) var progress: [String: SessionProgress] = [:]
    /// Today's timeline for the office, newest last.
    @Published private(set) var feed: [FeedEvent] = FeedLog.load()
    /// When each running subagent was first seen, for how long it has been at work.
    private(set) var subagentFirstSeen: [String: Date] = [:]
    @Published private(set) var restartCheck = RestartCheck(busy: [], subagents: [])
    @Published private(set) var macState = MacState.read()
    @Published private(set) var restorable: SessionSnapshot?
    @Published private(set) var restoreError: String?
    private var notifyWatcher: DispatchSourceFileSystemObject?
    @Published private(set) var usage: [AccountUsage] = []
    /// Profiles grouped by the account each is signed in to, re-read every poll so a /login shows.
    @Published private(set) var accounts = AccountMap(groups: [], profileKeys: [:], sessionKeys: [:])
    @Published private(set) var ci: [RepoCI] = []
    @Published private(set) var now = Date()
    @Published private(set) var homelab: HomelabStatus?
    @Published private(set) var homelabError: String?
    @Published var homelabExpanded = UserDefaults.standard.bool(forKey: "homelabExpanded") {
        didSet { UserDefaults.standard.set(homelabExpanded, forKey: "homelabExpanded") }
    }
    @Published private(set) var memory: SystemMemory?
    @Published private(set) var dockerVMBytes: UInt64?
    /// Tallest the sections below the header may be on the current screen; they scroll past it.
    @Published var maxBodyHeight: CGFloat = .greatestFiniteMagnitude
    /// Measured height of the sections; kept here so a change triggers a window resize.
    @Published var bodyHeight: CGFloat = 300
    @Published private(set) var prs: [PullRequest] = []
    @Published private(set) var prErrors: [String] = []
    private(set) var usageSamples: [UsageHistory.Sample] = UsageHistory.read()
    @Published private(set) var topApps: [AppMemory] = []
    @Published var prsExpanded = UserDefaults.standard.object(forKey: "prsExpanded") as? Bool ?? true {
        didSet { UserDefaults.standard.set(prsExpanded, forKey: "prsExpanded") }
    }
    @Published var memoryExpanded = UserDefaults.standard.bool(forKey: "memoryExpanded") {
        didSet {
            UserDefaults.standard.set(memoryExpanded, forKey: "memoryExpanded")
            if memoryExpanded { refreshTopApps() } else { topApps = [] }
        }
    }
    @Published var compact: Bool {
        didSet { UserDefaults.standard.set(compact, forKey: "compact") }
    }
    /// Leaves the panel out of screenshots, recordings and screen sharing.
    @Published var hideFromCapture = UserDefaults.standard.object(forKey: "hideFromCapture") == nil
        || UserDefaults.standard.bool(forKey: "hideFromCapture") {
        didSet { UserDefaults.standard.set(hideFromCapture, forKey: "hideFromCapture") }
    }
    /// The office window is on screen and not covered, so its animation should run.
    @Published var officeVisible = false
    /// The room as it was when you last looked at the office; "while you were away" is measured from it.
    @Published private(set) var officeSeen: OfficeBaseline?
    /// Which views are up: the floating widget, the office window (desktop), or both.
    @Published var displayMode = DisplayMode(rawValue: UserDefaults.standard.string(forKey: "displayMode") ?? "") ?? .widget {
        didSet {
            UserDefaults.standard.set(displayMode.rawValue, forKey: "displayMode")
            onDisplayModeChange?()
        }
    }
    var onDisplayModeChange: (() -> Void)?
    var showsOffice: Bool { displayMode != .widget }

    /// Set by the app delegate, which owns the window.
    var openOffice: (() -> Void)?
    var toggleOfficeFullScreen: (() -> Void)?
    @Published var officeFullScreen = false

    /// Before the first scan the room is empty, and a baseline taken then would report every
    /// session as new; the first scan takes it instead.
    private var scanned = false

    private(set) var prsLoaded = false

    func markOfficeSeen() {
        guard scanned else { return }
        officeSeen = officeSnapshot
    }

    @Published var soundOn: Bool {
        didSet { UserDefaults.standard.set(soundOn, forKey: "soundOn") }
    }

    private let client = CIClient()
    private var timers: [Timer] = []
    private var knownWaiting: Set<String> = []
    private var knownFailures: Set<Int> = []
    private var ciPrimed = false

    init() {
        compact = UserDefaults.standard.bool(forKey: "compact")
        soundOn = UserDefaults.standard.object(forKey: "soundOn") as? Bool ?? true
    }

    func start() {
        watchNotifications()
        SessionSnapshots.rotateIfRebooted(bootTime: macState.bootTime)
        if memoryExpanded { refreshTopApps() }
        refreshLocal(poll: true)
        refreshCI()
        refreshHomelab()
        refreshPRs()
        timers = [
            Timer.scheduledTimer(withTimeInterval: Config.prPollSeconds, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshPRs() }
            },
            Timer.scheduledTimer(withTimeInterval: Config.serverPollSeconds, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshHomelab() }
            },
            Timer.scheduledTimer(withTimeInterval: Config.sessionPollSeconds, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshLocal(poll: true) }
            },
            Timer.scheduledTimer(withTimeInterval: Config.ciPollSeconds, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshCI() }
            },
        ]
    }

    private var localRefresh: Task<Void, Never>?
    /// A refresh asked for while one was running; it runs once that one is done, as a poll if any
    /// of the requests was one, so slow scans cannot stall the every-N-polls checks.
    private var localRefreshQueued: (poll: Bool, any: Bool) = (false, false)
    /// Bumped when the restore banner is acted on, so a scan started before that cannot bring it back.
    private var restoreEpoch = 0
    /// Counts timer polls (not watcher-triggered refreshes) to space out the slower checks.
    private var tick = 0
    /// Reads sessions, transcripts, usage and memory off the main thread, then publishes the result.
    /// `poll` is true for the timer's 2 s polls; refreshes triggered by the notify hook skip the slow checks.
    func refreshLocal(poll: Bool = false) {
        guard localRefresh == nil else {
            localRefreshQueued = (localRefreshQueued.poll || poll, true)
            return
        }
        let epoch = restoreEpoch
        let tick = poll ? self.tick : -1
        if poll { self.tick += 1 }
        let input = LocalScan.Input(
            tick: tick, samples: usageSamples, topApps: memoryExpanded || showsOffice
        )
        localRefresh = Task {
            let scan = await Task.detached(priority: .userInitiated) { LocalScan.run(input) }.value
            apply(scan, restoreCurrent: epoch == restoreEpoch)
            localRefresh = nil
            let queued = localRefreshQueued
            localRefreshQueued = (false, false)
            if queued.any { refreshLocal(poll: queued.poll) }
        }
    }

    private func apply(_ scan: LocalScan, restoreCurrent: Bool) {
        let fresh = scan.sessions
        let waiting = Set(fresh.filter { $0.status == .waiting }.map(\.id))
        if !waiting.subtracting(knownWaiting).isEmpty { chime(.newWaiting) }
        knownWaiting = waiting

        recordFeed(scan)
        sessions = fresh
        claims = scan.claims
        handedOff = scan.handedOff
        relayed = scan.relayed
        subagents = scan.subagents
        restartCheck = RestartCheck(sessions: fresh, subagents: scan.subagents)
        questions = scan.questions
        let asking = Set(questions.keys)
        if !asking.subtracting(knownAsking).isEmpty { chime(.newWaiting) }
        knownAsking = asking
        waitReasons = scan.waitReasons
        if stages != scan.stages { stages = scan.stages }
        if subagentStages != scan.subagentStages { subagentStages = scan.subagentStages }
        if progress != scan.progress { progress = scan.progress }
        accounts = scan.accounts
        usage = scan.usage
        let crossed = Set(usage.flatMap { u in
            UsageWindow.allCases.flatMap { window -> [String] in
                guard let w = u[window] else { return [] }
                return Self.limitChimeAt.filter { w.usedPercent >= $0 }
                    .map { "\(u.account.key) \(window.rawValue) \(Int($0)) \(Int(w.resetsAt.timeIntervalSince1970))" }
            }
        })
        if let before = crossedLimits, !crossed.subtracting(before).isEmpty { chime(.limitCrossed) }
        crossedLimits = (crossedLimits ?? []).union(crossed)
        usageSamples = scan.samples
        memory = scan.memory
        now = Date()
        if let m = scan.macState { macState = m }
        if let r = scan.restorable, restoreCurrent { restorable = r.value }
        if let d = scan.dockerVMBytes { dockerVMBytes = d.value }
        if let apps = scan.topApps, memoryExpanded || showsOffice { topApps = apps }
        if !scanned {
            scanned = true
            if showsOffice { markOfficeSeen() }
        }
    }

    /// Adds what changed since the last scan to the timeline. The first scan only sets the
    /// starting point: everything already running at launch is not news.
    private func recordFeed(_ scan: LocalScan) {
        let now = Date()
        let running = Set(scan.subagents.values.flatMap { $0.map(\.agentId) })
        subagentFirstSeen = subagentFirstSeen.filter { running.contains($0.key) }
        for id in running where subagentFirstSeen[id] == nil {
            subagentFirstSeen[id] = scanned ? now : (scan.subagents.values.flatMap { $0 }.first { $0.agentId == id }?.lastActive ?? now)
        }
        guard scanned else { return }
        let old = FeedDiff.Snapshot(sessions: sessions, stages: stages, questions: questions,
                                    waitReasons: waitReasons, subagents: subagents)
        let new = FeedDiff.Snapshot(sessions: scan.sessions, stages: scan.stages, questions: scan.questions,
                                    waitReasons: scan.waitReasons, subagents: scan.subagents)
        let events = FeedDiff.events(from: old, to: new, staff: Staff.employees(for: scan.sessions),
                                     oldStaff: Staff.employees(for: sessions), now: now)
        appendFeed(events)
    }

    func appendFeed(_ events: [FeedEvent]) {
        guard !events.isEmpty else { return }
        feed = FeedLog.trimmed(feed + events)
        let snapshot = feed
        DispatchQueue.global(qos: .utility).async { FeedLog.save(snapshot) }
    }

    /// The Notification hook writes into this folder; refresh at once instead of on the next poll.
    private func watchNotifications() {
        let dir = WaitReasons.notifyDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refreshLocal() }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        notifyWatcher = src
    }

    /// Reopens every session open before the last restart, each in its own Ghostty tab.
    func restoreSessions() {
        guard let snap = restorable else { return }
        let sessions = snap.sessions.filter { $0.background != true }
        DispatchQueue.global(qos: .userInitiated).async {
            let err = SessionSnapshots.reopen(sessions)
            DispatchQueue.main.async {
                self.restoreError = err
                if err == nil {
                    SessionSnapshots.markRestored()
                    self.restoreEpoch += 1
                    self.restorable = nil
                }
            }
        }
    }

    func dismissRestore() {
        SessionSnapshots.markRestored()
        restoreEpoch += 1
        restorable = nil
    }

    /// `relay` hands off even with subagents running: the old session stays open to forward their
    /// results instead of the handoff being refused.
    func handoff(_ s: Session, relay: Bool = false) {
        let note = Move.handoffNote(for: s, usage: usage, accounts: accounts).map { " Note: \($0)." } ?? ""
        let op = beginStatus(s, "Handing off: asking the session to write its handoff..." + note)
        let statusline = SessionReader.readStatusline()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Handoff.run(s, statusline: statusline, force: relay) { line in
                DispatchQueue.main.async { self.setStatus(s, op, "Handing off: " + line) }
            }
            DispatchQueue.main.async {
                switch result {
                case .success: self.finishStatus(s, op, "Handed off: the new session is open in Ghostty." + note)
                case .failure(let why): self.finishStatus(s, op, "Handoff not done: \(why)")
                }
            }
        }
    }

    /// The account this session can continue on, when its own is near a limit.
    func moveTarget(_ s: Session) -> Profile? { Move.offer(for: s, usage: usage, accounts: accounts) }

    func accountLabel(_ p: Profile) -> String { accounts.label(of: p) }
    func accountLabel(_ s: Session) -> String { accounts.label(of: s) }

    func move(_ s: Session, to target: Profile) {
        let op = beginStatus(s, "Moving to \(self.accountLabel(target))...")
        let statusline = SessionReader.readStatusline()
        let usage = self.usage
        let accounts = self.accounts
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Move.run(s, to: target, statusline: statusline, usage: usage, accounts: accounts, force: false) { line in
                DispatchQueue.main.async { self.setStatus(s, op, "Moving: " + line) }
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let p): self.finishStatus(s, op, "Continues on \(p.name) (\(self.accountLabel(p))) in a new Ghostty tab.")
                case .failure(let why): self.finishStatus(s, op, "Not moved: \(why)")
                }
            }
        }
    }

    private func beginStatus(_ s: Session, _ note: String) -> UUID {
        let op = UUID()
        statusOwner[s.id] = op
        handoffStatus[s.id] = note
        return op
    }

    private func setStatus(_ s: Session, _ op: UUID, _ note: String) {
        guard statusOwner[s.id] == op else { return }
        handoffStatus[s.id] = note
    }

    /// Shows the result, then clears it after a while so the row returns to normal, unless another
    /// operation on the same session has started since.
    private func finishStatus(_ s: Session, _ op: UUID, _ note: String) {
        setStatus(s, op, note)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.statusNoteSeconds) {
            guard self.statusOwner[s.id] == op else { return }
            self.handoffStatus[s.id] = nil
            self.statusOwner[s.id] = nil
        }
    }

    /// Sessions that need you, in the order the jump shortcut visits them: waiting ones, longest
    /// wait first, then ones whose turn just finished, newest first.
    func jumpTargets() -> [Session] {
        let fg = sessions.filter { !$0.isBackground }
        return fg.filter { $0.status == .waiting }.sorted { $0.statusSince < $1.statusSince }
            + fg.filter { $0.status == .idle }.sorted { $0.statusSince > $1.statusSince }
    }

    private var jumpCycle: (ids: [String], index: Int, at: Date)?

    /// Brings the next session that needs you to the front, cursor in its prompt. Pressed again
    /// within a few seconds it moves on to the next one. False when no session needs you.
    @discardableResult
    func jump() -> Bool {
        let targets = jumpTargets()
        guard !targets.isEmpty else { return false }
        let ids = targets.map(\.id)
        var index = 0
        if let c = jumpCycle, Date().timeIntervalSince(c.at) < 8, c.ids == ids { index = (c.index + 1) % ids.count }
        jumpCycle = (ids, index, Date())
        TerminalFocus.focus(targets[index])
        return true
    }

    private var prFetch: Task<Void, Never>?
    private var ciFetch: Task<Void, Never>?

    /// Skipped while a fetch is still running, so a slow network cannot stack polls or let an
    /// older result land after a newer one.
    func refreshPRs() {
        guard prFetch == nil else { return }
        prFetch = Task {
            let result = await client.fetchPRs()
            prs = result.prs
            prErrors = result.errors
            prsLoaded = true
            if var seen = officeSeen, !seen.prsKnown {
                seen.prsForYou = Set(prs.filter { $0.state.needsYou }.map(\.id))
                seen.prsKnown = true
                officeSeen = seen
            }
            prFetch = nil
        }
    }

    func limitETA(_ u: AccountUsage, _ window: UsageWindow) -> Date? {
        guard let w = u[window], w.resetsAt > now else { return nil }
        return UsageHistory.limitETA(account: u.account.key, window: window, current: w, samples: usageSamples, now: now)
    }

    var swapHot: Bool { (memory?.swapUsedBytes ?? 0) >= Config.swapWarnBytes }
    var prsNeedingYou: Int { prs.filter { $0.state.needsYou }.count }

    func refreshTopApps() {
        Task {
            let apps = await Task.detached(priority: .userInitiated) { MemoryReader.topApps(limit: Config.topAppsLimit) }.value
            if memoryExpanded { topApps = apps }
        }
    }

    var memoryHot: Bool {
        guard let m = memory, m.totalBytes > 0 else { return false }
        return Double(m.usedBytes) / Double(m.totalBytes) * 100 >= Config.memoryWarnUsed
    }

    func refreshCI() {
        guard ciFetch == nil else { return }
        ciFetch = Task {
            defer { ciFetch = nil }
            let results = await client.fetchAll()
            let ids = Set(results.flatMap { $0.failures.filter { !$0.scheduled }.map(\.id) })
            if ciPrimed && !ids.subtracting(knownFailures).isEmpty { chime(.ciFailed) }
            if ciPrimed {
                let fresh = results.flatMap { r in r.failures.filter { !knownFailures.contains($0.id) }.map { (r.label, $0) } }
                let fixed = knownFailures.subtracting(ids).count
                appendFeed(fresh.map { repo, f in
                    FeedEvent(at: Date(), who: "CI", lookSeed: nil, text: "\(repo): \(f.workflow) failed on \(f.branch)", kind: .fail)
                } + (fixed > 0 ? [FeedEvent(at: Date(), who: "CI", lookSeed: nil,
                                            text: "\(fixed) failure\(fixed == 1 ? "" : "s") cleared", kind: .pass)] : []))
            }
            knownFailures = ids
            ciPrimed = true
            ci = results
            if var seen = officeSeen, !seen.ciKnown {
                seen.ciFailures = Set(results.flatMap { $0.failures.map(\.id) })
                seen.ciKnown = true
                officeSeen = seen
            }
        }
    }

    func refreshHomelab() {
        Task {
            switch await HomelabClient.fetch() {
            case nil: break
            case .success(let s):
                homelab = s
                homelabError = nil
            case .failure(let e):
                homelabError = e.localizedDescription
            }
        }
    }

    var homelabHot: Bool {
        guard let card = Config.server else { return false }
        guard let h = homelab else { return homelabError != nil }
        return h.memPct >= Config.memoryWarnUsed
            || h.loadPct >= PanelThresholds.loadMax
            || (h.tempC ?? 0) >= card.tempBadC
            || !h.guestsDown.isEmpty
    }

    var waitingCount: Int { sessions.filter { $0.status == .waiting }.count }
    var askingCount: Int { questions.count }
    /// Failures that need someone now; a failed nightly waits for its next run and is only a notice.
    var failureCount: Int { ci.reduce(0) { $0 + $1.failures.filter { !$0.scheduled }.count } }
    var nightlyFailureCount: Int { ci.reduce(0) { $0 + $1.failures.filter(\.scheduled).count } }
    var lowContextCount: Int {
        // Only sessions the panel can act on: a background session gets no handoff button, and one
        // that already wrote its handoff has a continuation.
        sessions.filter {
            ($0.ctxRemaining ?? 100) <= Config.ctxCriticalRemaining && !$0.isBackground
                && !handedOff.contains(String($0.id.prefix(8)))
        }.count
    }

    var attention: Attention {
        if failureCount > 0 || waitingCount > 0 || askingCount > 0 { return .alert }
        let usageHot = usage.contains { u in
            UsageWindow.allCases.compactMap { u[$0] }.contains {
                $0.resetsAt > now && $0.usedPercent >= Config.usageWarnUsed
            }
        }
        let limitSoon = usage.contains { u in
            UsageWindow.allCases.contains { limitETA(u, $0) != nil }
        }
        let warn = nightlyFailureCount > 0 || lowContextCount > 0 || usageHot || limitSoon || memoryHot || swapHot || homelabHot
        return warn ? .warn : .calm
    }

    enum Chime: String {
        case newWaiting = "Glass"
        case limitCrossed = "Sosumi"
        case ciFailed = "Basso"
    }

    private func chime(_ c: Chime) {
        guard soundOn else { return }
        NSSound(named: NSSound.Name(c.rawValue))?.play()
    }
}
