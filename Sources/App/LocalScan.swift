import Foundation

/// One read of everything local the panel shows: sessions, transcripts, usage, memory. It spawns
/// processes and reads multi-MB transcripts, so `Store` runs it off the main thread.
struct LocalScan {
    struct Input {
        /// Timer poll number, or -1 for a refresh triggered by the notify hook, which skips the
        /// checks that only need to run every few polls.
        let tick: Int
        let samples: [UsageHistory.Sample]
        let topApps: Bool

        func every(_ n: Int) -> Bool { tick >= 0 && tick % n == 0 }
    }

    /// A value that is only read on some polls; nil means "not read this time, keep the old one".
    struct Reading<T> { let value: T }

    let sessions: [Session]
    let claims: [String: String]
    let handedOff: Set<String>
    let relayed: Set<String>
    let subagents: [String: [RunningSubagent]]
    let questions: [String: String]
    let waitReasons: [String: WaitReason]
    let stages: [String: SessionStage]
    /// Each running subagent's own stage, by agent id.
    let subagentStages: [String: SessionStage]
    let progress: [String: SessionProgress]
    let accounts: AccountMap
    let usage: [AccountUsage]
    let samples: [UsageHistory.Sample]
    let memory: SystemMemory
    let macState: MacState?
    let restorable: Reading<SessionSnapshot?>?
    let dockerVMBytes: Reading<UInt64?>?
    let topApps: [AppMemory]?

    static func run(_ input: Input) -> LocalScan {
        let statusline = SessionReader.readStatusline()
        let everySession = SessionReader.readSessions(statusline: statusline, includeStale: true)
        let sessions = SessionReader.hidingStale(everySession)
        let accounts = Accounts.map(sessions: everySession, statusline: statusline)
        let usage = SessionReader.readUsage(statusline: statusline, accounts: accounts)

        var macState: MacState?
        var restorable: Reading<SessionSnapshot?>?
        if input.every(Config.snapshotEveryTicks) {
            let state = MacState.read()
            SessionSnapshots.save(sessions, statusline: statusline, bootTime: state.bootTime,
                                  branch: { Git.branch(at: $0) })
            macState = state
            restorable = Reading(value: SessionSnapshots.pendingRestore(live: sessions))
        }

        let subagents = sessions.reduce(into: [String: [RunningSubagent]]()) { acc, s in
            let a = Subagents.running(for: s, statusline: statusline)
            if !a.isEmpty { acc[s.id] = a }
        }
        let stages = sessions.reduce(into: [String: SessionStage]()) { acc, s in
            acc[s.id] = Stages.current(for: s, statusline: statusline, subagentsRunning: subagents[s.id] != nil)
        }
        return LocalScan(
            sessions: sessions,
            claims: sessions.reduce(into: [:]) { acc, s in acc[s.id] = Claims.read(for: s.id)?.note },
            handedOff: Handoff.handedOff(),
            relayed: Handoff.relayed(),
            subagents: subagents,
            questions: sessions.reduce(into: [:]) { acc, s in
                acc[s.id] = Questions.pending(for: s, statusline: statusline)
            },
            waitReasons: sessions.filter { $0.status == .waiting }.reduce(into: [:]) { acc, s in
                acc[s.id] = WaitReasons.reason(for: s, statusline: statusline)
            },
            stages: stages,
            subagentStages: sessions.reduce(into: [:]) { acc, s in
                for a in subagents[s.id] ?? [] {
                    acc[a.agentId] = Stages.subagent(a, of: s, statusline: statusline)
                }
            },
            progress: sessions.reduce(into: [:]) { acc, s in
                acc[s.id] = Progress.current(for: s, stage: stages[s.id], statusline: statusline)
            },
            accounts: accounts,
            usage: usage,
            samples: UsageHistory.record(usage, existing: input.samples),
            memory: MemoryReader.system(),
            macState: macState,
            restorable: restorable,
            dockerVMBytes: input.every(Config.processScanEveryTicks)
                ? Reading(value: MemoryReader.appBytes(named: Config.dockerVMName)) : nil,
            topApps: input.topApps && input.every(Config.topAppsEveryTicks)
                ? MemoryReader.topApps(limit: Config.topAppsLimit) : nil
        )
    }
}
