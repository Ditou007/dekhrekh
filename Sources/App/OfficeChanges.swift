import SwiftUI

/// What the room looked like when you last looked at it.
struct OfficeBaseline {
    let at: Date
    let status: [String: SessionStatus]
    let names: [String: String]
    let tasks: [String: TaskProgress]
    let asking: Set<String>
    var ciFailures: Set<Int>
    var prsForYou: Set<String>
    /// CI and pull requests load after the sessions; until they do, the baseline has none to compare.
    var ciKnown: Bool
    var prsKnown: Bool
}

/// One line of "while you were away".
struct OfficeChange: Identifiable {
    let id: String
    let text: String
    let color: Color
}

enum OfficeChanges {
    /// Most urgent first: who wants you, then what broke, then what finished or moved on.
    static func between(_ before: OfficeBaseline, _ now: OfficeBaseline) -> [OfficeChange] {
        var needs: [OfficeChange] = []
        var broke: [OfficeChange] = []
        var moved: [OfficeChange] = []
        for (id, status) in now.status {
            let name = now.names[id] ?? id
            guard let was = before.status[id] else {
                moved.append(.init(id: "new-\(id)", text: "\(name) started", color: Office.work))
                continue
            }
            if status == .waiting && was != .waiting {
                needs.append(.init(id: "wait-\(id)", text: "\(name) is waiting for permission", color: Office.needs))
            } else if now.asking.contains(id) && !before.asking.contains(id) {
                needs.append(.init(id: "ask-\(id)", text: "\(name) asked you something", color: Office.needs))
            } else if (was == .busy || was == .shell) && status == .idle {
                moved.append(.init(id: "done-\(id)", text: "\(name) finished its turn", color: Office.pass))
            }
            if let t = now.tasks[id], let old = before.tasks[id], t.done > old.done {
                moved.append(.init(id: "tasks-\(id)", text: "\(name): \(old.done)/\(old.total) to \(t.done)/\(t.total) tasks",
                                   color: Office.pass))
            }
        }
        for (id, name) in before.names where now.status[id] == nil {
            moved.append(.init(id: "gone-\(id)", text: "\(name) closed", color: Office.paperFaint))
        }
        let newFailures = !before.ciKnown ? 0 : now.ciFailures.subtracting(before.ciFailures).count
        if newFailures > 0 {
            broke.append(.init(id: "ci", text: "\(newFailures) new CI failure\(newFailures == 1 ? "" : "s")", color: Office.fail))
        }
        let fixed = !before.ciKnown ? 0 : before.ciFailures.subtracting(now.ciFailures).count
        if fixed > 0 {
            moved.append(.init(id: "ci-fixed", text: "\(fixed) CI failure\(fixed == 1 ? "" : "s") cleared", color: Office.pass))
        }
        let prs = !before.prsKnown ? 0 : now.prsForYou.subtracting(before.prsForYou).count
        if prs > 0 {
            needs.append(.init(id: "prs", text: "\(prs) pull request\(prs == 1 ? "" : "s") now need\(prs == 1 ? "s" : "") you", color: Office.needs))
        }
        return needs + broke + moved
    }
}

extension Store {
    var officeSnapshot: OfficeBaseline {
        OfficeBaseline(
            at: Date(),
            status: sessions.reduce(into: [:]) { $0[$1.id] = $1.status },
            names: sessions.reduce(into: [:]) { $0[$1.id] = $1.name },
            tasks: stages.compactMapValues(\.tasks),
            asking: Set(questions.keys),
            ciFailures: Set(ci.flatMap { $0.failures.map(\.id) }),
            prsForYou: Set(prs.filter { $0.state.needsYou }.map(\.id)),
            ciKnown: !ci.isEmpty,
            prsKnown: prsLoaded
        )
    }

    var officeChanges: [OfficeChange] {
        guard let seen = officeSeen else { return [] }
        return OfficeChanges.between(seen, officeSnapshot)
    }
}
