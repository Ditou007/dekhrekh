import Foundation

/// What a session is doing right now, read from the kind of tool calls it makes.
enum WorkPhase: String {
    case exploring, researching, planning, editing, testing, committing, shipping, delegating, thinking
}

/// Progress through the session's own task list (TodoWrite, or TaskCreate / TaskUpdate).
struct TaskProgress: Equatable {
    let done: Int
    let total: Int
    /// The item in progress (its activeForm when it has one), else the next pending one.
    let current: String?

    var summary: String {
        guard total > 0 else { return "" }
        if done == total { return "\(done)/\(total) done" }
        return "\(done)/\(total)" + (current.map { " " + $0 } ?? "")
    }
}

struct SessionStage: Equatable {
    let phase: WorkPhase?
    /// A short reason: the test command, the file being edited, `git push`.
    let detail: String?
    let tasks: TaskProgress?
    /// The last test or build command exited with an error; nil when none ran or it is unknown.
    let testsFailed: Bool?
    /// The last thing the user typed into this session, read in the same pass.
    var lastPrompt: String? = nil
    /// When it was typed: progress counts from there, as each request is its own piece of work.
    var lastPromptAt: Date? = nil

    var isEmpty: Bool { phase == nil && tasks == nil }

    /// "testing (npm test) · 3/7 Add retry tests"
    var summary: String {
        let phasePart = phase.map { p in p.rawValue + (detail.map { " (\($0))" } ?? "") }
        return [phasePart, tasks.map(\.summary)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// One transcript line, reduced to what the stage needs. Built by `Stages`, so the classifier
/// below stays free of file I/O.
enum StageEvent {
    case toolUse(id: String?, name: String, input: [String: Any])
    case toolResult(id: String, text: String, isError: Bool, extra: [String: Any]?)
    case text
    case permissionMode(String)
    case prompt(String, Date?)
}

enum StageClassifier {
    /// How many classified calls are looked at: a few reads between edits are still editing.
    static let window = 6

    static func classify(_ events: [StageEvent], busy: Bool, subagentsRunning: Bool) -> SessionStage? {
        var recent: [(phase: WorkPhase, detail: String?, id: String?)] = []
        var lastWasText = false
        var planMode = false
        var lastTestId: String?
        var testsFailed: Bool?
        var results: [String: Bool] = [:]
        var lastPrompt: String?
        var lastPromptAt: Date?

        for e in events {
            switch e {
            case let .toolUse(id, name, input):
                lastWasText = false
                if name == "ExitPlanMode" { planMode = false }
                guard let p = phase(tool: name, input: input) else { continue }
                recent.append((p.phase, p.detail, id))
                if p.phase == .testing { lastTestId = id; testsFailed = nil }
            case let .toolResult(id, _, isError, _):
                results[id] = isError
                if id == lastTestId { testsFailed = isError }
            case .text:
                lastWasText = true
            case let .permissionMode(mode):
                planMode = mode == "plan"
            case let .prompt(text, at):
                lastPrompt = text
                lastPromptAt = at
            }
        }

        let tasks = TaskList.progress(events)
        let window = recent.suffix(Self.window)
        var picked: (phase: WorkPhase, detail: String?)?
        if planMode {
            picked = (.planning, nil)
        } else if lastWasText && busy {
            picked = (.thinking, nil)
        } else if let busyHand = window.last(where: { $0.phase != .exploring }) {
            picked = (busyHand.phase, busyHand.detail)
        } else if let last = window.last {
            picked = (last.phase, last.detail)
        }
        if subagentsRunning, picked == nil || picked?.phase == .exploring || picked?.phase == .thinking {
            picked = (.delegating, picked?.phase == .delegating ? picked?.detail : nil)
        }
        guard picked != nil || tasks != nil || lastPrompt != nil else { return nil }
        return SessionStage(phase: picked?.phase, detail: picked?.detail, tasks: tasks,
                            testsFailed: picked?.phase == .testing ? testsFailed : nil,
                            lastPrompt: lastPrompt.map { oneLine($0, max: 300) }, lastPromptAt: lastPromptAt)
    }

    /// The phase one tool call belongs to, or nil for calls that say nothing about it (MCP tools,
    /// task-list updates, questions to the user).
    static func phase(tool: String, input: [String: Any]) -> (phase: WorkPhase, detail: String?)? {
        let file = (input["file_path"] as? String ?? input["notebook_path"] as? String)
            .map { ($0 as NSString).lastPathComponent }
        switch tool {
        case "Read", "Grep", "Glob", "LS", "NotebookRead":
            return (.exploring, file ?? (input["pattern"] as? String).map { oneLine($0, max: 40) })
        case "WebSearch", "WebFetch":
            return (.researching, ((input["query"] ?? input["url"]) as? String).map { oneLine($0, max: 40) })
        case "Edit", "Write", "MultiEdit", "NotebookEdit":
            return (.editing, file)
        case "Task", "Agent":
            return (.delegating, (input["description"] as? String).map { oneLine($0, max: 40) })
        case "ExitPlanMode", "EnterPlanMode":
            return (.planning, nil)
        case "Bash":
            guard let cmd = input["command"] as? String, let p = bashPhase(cmd) else { return nil }
            return (p, oneLine(commandSummary(cmd), max: 40))
        default:
            return nil
        }
    }

    private static let shipping = [
        "git push", "gh pr create", "gh pr merge", "gh run watch", "gh release create", "dekhrekh ci --wait",
        "lookout ci --wait", "npm publish", "pnpm publish", "yarn publish", "cargo publish", "fly deploy",
        "vercel deploy", "vercel --prod",
    ]
    private static let committing = ["git add", "git commit", "git rebase", "git merge", "git cherry-pick"]
    private static let testing = [
        "go test", "cargo test", "swift test", "./test.sh", "pytest", "jest", "vitest", "rspec",
        "playwright test", "npm test", "npm run test", "yarn test", "pnpm test", "bun test",
        "npm run build", "yarn build", "pnpm build", "pnpm run build", "cargo build", "swift build",
        "./build.sh", "swiftc", "tsc", "eslint", "make", "npm run lint", "pnpm lint", "pnpm typecheck",
        "npm run typecheck", "go build", "go vet", "mvn ", "gradle",
    ]
    private static let exploring = [
        "git status", "git diff", "git log", "git show", "git branch", "ls", "cat", "grep", "rg", "find",
        "head", "tail", "sed -n", "wc", "tree", "pwd",
    ]

    /// Classifies a shell command by its first recognised step, skipping `cd` and env prefixes, so
    /// `cd app && npm test` is testing. The strongest phase in a chain wins: `git add && git commit
    /// && git push` is shipping.
    static func bashPhase(_ command: String) -> WorkPhase? {
        let found = steps(command).compactMap(stepPhase)
        for p in [WorkPhase.shipping, .committing, .testing, .exploring] where found.contains(p) { return p }
        return nil
    }

    private static func stepPhase(_ step: String) -> WorkPhase? {
        let s = stripEnv(step)
        func starts(_ list: [String]) -> Bool {
            list.contains { s == $0.trimmingCharacters(in: .whitespaces) || s.hasPrefix($0.hasSuffix(" ") ? $0 : $0 + " ") }
        }
        if starts(shipping) { return .shipping }
        if starts(committing) { return .committing }
        if starts(testing) || s.hasPrefix("npx tsc") || s.hasPrefix("npx vitest") || s.hasPrefix("npx jest")
            || s.hasPrefix("npx playwright test") || s.hasPrefix("npx eslint") || s.contains(" test ") && s.hasPrefix("python") {
            return .testing
        }
        if starts(exploring) { return .exploring }
        return nil
    }

    /// `FOO=1 BAR=2 npm test` -> `npm test`; `timeout 60 x` -> `x`.
    private static func stripEnv(_ step: String) -> String {
        var words = step.split(separator: " ", omittingEmptySubsequences: true)
        while let w = words.first, w.contains("="), !w.hasPrefix("-") { words.removeFirst() }
        if words.first == "timeout", words.count > 2 { words.removeFirst(2) }
        return words.joined(separator: " ")
    }

    /// The step of a chain worth showing: the one that decided the phase.
    static func commandSummary(_ command: String) -> String {
        guard let phase = bashPhase(command) else { return command }
        return steps(command).first { stepPhase($0) == phase }.map(stripEnv) ?? command
    }

    /// A chain split into its commands, with redirections (`2>&1`, `> out.txt`) dropped.
    private static func steps(_ command: String) -> [String] {
        let words = command.replacingOccurrences(of: ">&", with: ">")
            .components(separatedBy: CharacterSet(charactersIn: "\n;|&"))
        return words
            .map { step in
                step.split(separator: " ").prefix { !$0.contains(">") && !$0.hasPrefix("<") }.joined(separator: " ")
            }
            .filter { !$0.isEmpty && !$0.hasPrefix("cd ") && !$0.hasPrefix("#") }
    }
}

/// Rebuilds a session's task list from its tool calls. Two mechanisms exist: TodoWrite sends the
/// whole list each time; TaskCreate / TaskUpdate change one task per call, so the list is replayed.
enum TaskList {
    struct Item {
        var subject: String
        var activeForm: String?
        var status: String
    }

    static func progress(_ events: [StageEvent]) -> TaskProgress? {
        var todo: [Item]?
        var tasks: [(id: String, item: Item)] = []
        var created: [String: Item] = [:]
        var createdOrder: [String] = []
        var nextId = 1

        for e in events {
            switch e {
            case .toolUse(_, "TodoWrite", let input):
                todo = (input["todos"] as? [[String: Any]])?.map {
                    Item(subject: $0["content"] as? String ?? "", activeForm: $0["activeForm"] as? String,
                         status: $0["status"] as? String ?? "pending")
                }
            case .toolUse(let id, "TaskCreate", let input):
                let item = Item(subject: input["subject"] as? String ?? "", activeForm: input["activeForm"] as? String,
                                status: "pending")
                // The id is only known from the result; until then it waits under the call's id.
                let key = id ?? "call-\(nextId)"
                created[key] = item
                createdOrder.append(key)
            case let .toolResult(id, text, isError, extra):
                guard let item = created.removeValue(forKey: id) else { continue }
                createdOrder.removeAll { $0 == id }
                if isError { continue }
                let taskId = taskId(text: text, extra: extra) ?? String(nextId)
                if let n = Int(taskId) { nextId = max(nextId, n + 1) }
                tasks.append((taskId, item))
            case .toolUse(_, "TaskUpdate", let input):
                let raw = input["taskId"] ?? input["id"]
                guard let tid = (raw as? String) ?? (raw as? NSNumber).map({ $0.stringValue }),
                      let i = tasks.firstIndex(where: { $0.id == tid })
                else { continue }
                if let status = input["status"] as? String {
                    if status == "deleted" { tasks.remove(at: i); continue }
                    tasks[i].item.status = status
                }
                if let s = input["subject"] as? String { tasks[i].item.subject = s }
                if let a = input["activeForm"] as? String { tasks[i].item.activeForm = a }
            default:
                continue
            }
        }
        // A create whose result has not arrived yet still counts.
        let pending = createdOrder.compactMap { created[$0] }
        let items = tasks.isEmpty && pending.isEmpty ? (todo ?? []) : tasks.map(\.item) + pending
        guard !items.isEmpty else { return nil }
        let done = items.filter { $0.status == "completed" }.count
        let current = items.first { $0.status == "in_progress" }.map { $0.activeForm ?? $0.subject }
            ?? items.first { $0.status == "pending" }?.subject
        return TaskProgress(done: done, total: items.count, current: current.map { oneLine($0, max: 60) })
    }

    /// "Task #3 created successfully: ..." in the result text, or an id in the structured result.
    private static func taskId(text: String, extra: [String: Any]?) -> String? {
        if let task = extra?["task"] as? [String: Any], let id = task["id"] {
            return (id as? String) ?? (id as? NSNumber)?.stringValue
        }
        if let id = extra?["taskId"] ?? extra?["id"] {
            return (id as? String) ?? (id as? NSNumber)?.stringValue
        }
        guard let hash = text.range(of: "#") else { return nil }
        let digits = text[hash.upperBound...].prefix { $0.isNumber }
        return digits.isEmpty ? nil : String(digits)
    }
}

/// Reads stages from transcripts, cached against each transcript's modification date: the panel
/// polls every 2 s and a transcript tail is megabytes.
enum Stages {
    private static var cache: [String: (modified: Date, busy: Bool, agents: Bool, stage: SessionStage?)] = [:]
    private static let lock = NSLock()

    /// A running subagent's own stage, from its log. It is always mid-turn while it runs.
    static func subagent(_ a: RunningSubagent, of s: Session, statusline: StatusFeeds) -> SessionStage? {
        guard let url = Subagents.log(a.agentId, of: s, statusline: statusline) else { return nil }
        let key = "agent:" + a.agentId
        let modified = a.lastActive
        lock.lock()
        let hit = cache[key]
        lock.unlock()
        if let hit, hit.modified == modified { return hit.stage }
        let stage = StageClassifier.classify(events(TranscriptReader.tailLines(url), sidechain: true),
                                             busy: true, subagentsRunning: false)
        lock.lock()
        cache[key] = (modified, true, false, stage)
        lock.unlock()
        return stage
    }

    static func current(for s: Session, statusline: StatusFeeds, subagentsRunning: Bool? = nil) -> SessionStage? {
        guard let url = TranscriptReader.path(sessionId: s.id, statusline: statusline) else { return nil }
        let modified = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
            ?? .distantPast
        let busy = s.status == .busy || s.status == .shell
        let agents = subagentsRunning ?? !Subagents.running(for: s, statusline: statusline).isEmpty
        lock.lock()
        let hit = cache[s.id]
        lock.unlock()
        if let hit, hit.modified == modified, hit.busy == busy, hit.agents == agents { return hit.stage }
        let stage = StageClassifier.classify(events(TranscriptReader.tailLines(url)), busy: busy, subagentsRunning: agents)
        lock.lock()
        cache[s.id] = (modified, busy, agents, stage)
        lock.unlock()
        return stage
    }

    /// Main-thread events only: subagent (sidechain) calls belong to the helpers, not the session.
    /// A subagent's own log is all sidechain, so it is read with `sidechain: true`.
    static func events(_ lines: [String], sidechain: Bool = false) -> [StageEvent] {
        var out: [StageEvent] = []
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in lines {
            // Cheap filter before parsing: most lines are neither of these.
            guard line.contains("\"assistant\"") || line.contains("\"user\"") || line.contains("permission-mode")
            else { continue }
            guard let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let type = obj["type"] as? String,
                  (obj["isSidechain"] as? Bool == true) == sidechain
            else { continue }
            switch type {
            case "permission-mode":
                if let m = obj["permissionMode"] as? String { out.append(.permissionMode(m)) }
            case "assistant":
                let blocks = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                for b in blocks {
                    if b["type"] as? String == "tool_use" {
                        out.append(.toolUse(id: b["id"] as? String, name: b["name"] as? String ?? "",
                                            input: b["input"] as? [String: Any] ?? [:]))
                    } else if b["type"] as? String == "text",
                              !(b["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        out.append(.text)
                    }
                }
            case "user":
                let content = (obj["message"] as? [String: Any])?["content"]
                if !sidechain, obj["isMeta"] as? Bool != true, let text = humanText(content),
                   TranscriptReader.isHumanPrompt(text) {
                    out.append(.prompt(text, stamp.date(from: obj["timestamp"] as? String ?? "")))
                    continue
                }
                let blocks = content as? [[String: Any]] ?? []
                for b in blocks where b["type"] as? String == "tool_result" {
                    guard let id = b["tool_use_id"] as? String else { continue }
                    let text: String
                    if let s = b["content"] as? String { text = s }
                    else { text = (b["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? "" }
                    out.append(.toolResult(id: id, text: String(text.prefix(300)), isError: b["is_error"] as? Bool == true,
                                           extra: obj["toolUseResult"] as? [String: Any]))
                }
            default:
                continue
            }
        }
        return out
    }
}

/// What the user typed: a plain string, or text blocks with no tool result among them.
private func humanText(_ content: Any?) -> String? {
    if let s = content as? String { return s }
    guard let blocks = content as? [[String: Any]],
          !blocks.contains(where: { $0["type"] as? String == "tool_result" })
    else { return nil }
    let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
    return text.isEmpty ? nil : text
}

extension SessionStage {
    var json: [String: Any] {
        [
            "phase": phase?.rawValue as Any? ?? NSNull(),
            "detail": detail as Any? ?? NSNull(),
            "tasks_done": tasks?.done as Any? ?? NSNull(),
            "tasks_total": tasks?.total as Any? ?? NSNull(),
            "current_task": tasks?.current as Any? ?? NSNull(),
            "tests_failed": testsFailed as Any? ?? NSNull(),
        ]
    }
}
