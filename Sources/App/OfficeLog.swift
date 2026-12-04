import SwiftUI

/// The desk log at the foot of the floor: one row per session with everything the widget shows
/// about it, plus who sits there, the models, and the last thing you asked it. The handoff and
/// "Continue on" actions work from here too.
struct DeskLog: View {
    @ObservedObject var store: Store
    let staff: [String: Staff.Employee]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Desk log").font(Office.title(15))
                Text(sessionCountLabel(store.sessions)).font(Office.text(12)).foregroundColor(Office.paperDim)
                Spacer()
                Text("Click a row to go to its terminal").font(Office.text(11.5)).foregroundColor(Office.paperFaint)
            }
            ScrollView(.vertical) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 0) {
                    GridRow {
                        ForEach(["Who", "Session", "Model", "Status", "Stage", "Context", "Latest"], id: \.self) { h in
                            Text(h).font(Office.medium(11)).foregroundColor(Office.paperFaint)
                        }
                        Text("")
                    }
                    .padding(.bottom, 6)
                    ForEach(store.sessions) { s in
                        Divider().overlay(Office.metal).gridCellUnsizedAxes(.horizontal)
                        LogRow(store: store, session: s, employee: staff[s.id], now: now)
                    }
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.automatic)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Rectangle().fill(Office.night.opacity(0.9)))
        .overlay(Rectangle().stroke(Office.metal, lineWidth: 3))
        .shadow(color: .black.opacity(0.35), radius: 0, x: 4, y: 4)
    }
}

private struct LogRow: View {
    @ObservedObject var store: Store
    let session: Session
    let employee: Staff.Employee?
    let now: Date
    @ViewState private var hovering = false

    var body: some View {
        let stage = store.stages[session.id]
        let agents = store.subagents[session.id] ?? []
        GridRow {
            HStack(spacing: 6) {
                Rectangle().fill(employee?.look.shirt ?? Office.paperFaint).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(employee?.name ?? "?").font(Office.title(13))
                    Text(employee?.project ?? "").font(Office.text(11)).foregroundColor(Office.paperFaint).lineLimit(1)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(session.name).font(Office.medium(12.5)).lineLimit(1).truncationMode(.tail)
                Text("\(session.profile.name) · \(store.accountLabel(session))\(session.isBackground ? " · background" : "")")
                    .font(Office.text(11)).foregroundColor(Office.paperFaint).lineLimit(1)
            }
            .frame(maxWidth: 260, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(session.model ?? "-").font(Office.medium(12)).foregroundColor(Office.lamp.opacity(0.9))
                Text(helperModels(agents) ?? session.effort.map { "effort \($0)" } ?? "")
                    .font(Office.text(11)).foregroundColor(Office.paperFaint).lineLimit(1)
            }
            Text(status).font(Office.medium(12)).foregroundColor(statusColor).lineLimit(1)
            VStack(alignment: .leading, spacing: 1) {
                Text(stage.map(\.summary).flatMap { $0.isEmpty ? nil : $0 } ?? "-")
                    .font(Office.text(12)).foregroundColor(stage?.testsFailed == true ? Office.fail : Office.work).lineLimit(1)
                if !agents.isEmpty {
                    Text("\(agents.count) helper\(agents.count == 1 ? "" : "s"): " + agents.map { Staff.helperName($0.agentId) }.joined(separator: ", "))
                        .font(Office.text(11)).foregroundColor(Office.paperFaint).lineLimit(1)
                }
            }
            .frame(maxWidth: 300, alignment: .leading)
            contextCell
            Text(latest.text).font(Office.text(12)).foregroundColor(latest.color).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .padding(.vertical, 7)
        .background(hovering ? Color.white.opacity(0.04) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { TerminalFocus.focus(session) }
        .onHover { hovering = $0 }
        .help(session.cwd)
    }

    /// "2 helpers on Opus 5.5" or "Sonnet 5.5, Haiku 4.5" when they differ.
    private func helperModels(_ agents: [RunningSubagent]) -> String? {
        let models = agents.compactMap(\.model)
        guard !models.isEmpty else { return nil }
        let unique = Array(Set(models)).sorted()
        return unique.count == 1 ? "helpers on \(unique[0])" : "helpers: " + unique.joined(separator: ", ")
    }

    private var status: String {
        let since = ago(session.statusSince, now: now)
        if session.status == .waiting { return "waiting \(since)" }
        if store.questions[session.id] != nil { return "your turn \(since)" }
        return "\(session.status.rawValue) \(since)"
    }

    private var statusColor: Color {
        if session.status == .waiting || store.questions[session.id] != nil { return Office.needs }
        if session.status == .busy || session.status == .shell { return Office.work }
        return Office.paperDim
    }

    @ViewBuilder
    private var contextCell: some View {
        if let r = session.ctxRemaining {
            let used = min(max(100 - r, 0), 100)
            let color = r <= Config.ctxCriticalRemaining ? Office.fail : (r <= Config.ctxWarnRemaining ? Office.needs : Office.pass)
            HStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    Rectangle().fill(Office.metal)
                    Rectangle().fill(color).frame(width: 46 * used / 100)
                }
                .frame(width: 46, height: 6)
                Text("\(Int(used.rounded()))%").font(Office.text(11.5)).foregroundColor(color)
            }
        } else {
            Text("-").foregroundColor(Office.paperFaint)
        }
    }

    private var latest: (text: String, color: Color) {
        if let note = store.handoffStatus[session.id] { return (note, Office.work) }
        if let q = store.questions[session.id] { return ("Asks: " + q, Office.needs) }
        if let w = store.waitReasons[session.id] { return ("Waiting on: " + w.summary, Office.needs) }
        if let p = store.stages[session.id]?.lastPrompt { return ("You: " + p, Office.paperDim) }
        if let c = store.claims[session.id] { return (c, Office.paperFaint) }
        return ("", Office.paperFaint)
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 6) {
            if store.handoffStatus[session.id] == nil, !session.isBackground,
               let r = session.ctxRemaining, r <= Handoff.offerBelowRemaining,
               !store.handedOff.contains(String(session.id.prefix(8))) {
                let relay = !(store.subagents[session.id] ?? []).isEmpty
                Button(relay ? "Hand off, relay" : "Hand off") { store.handoff(session, relay: relay) }
                    .help("Write a handoff and continue in a new session with the same folder, account, model and effort.")
            }
            if store.handoffStatus[session.id] == nil, let target = store.moveTarget(session) {
                Button("Continue on \(store.accountLabel(target))") { store.move(session, to: target) }
                    .help("Its account is near a limit: resume the same conversation on \(target.name).")
            }
        }
        .controlSize(.small)
    }
}
