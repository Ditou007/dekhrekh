import SwiftUI

struct SessionsSection: View {
    @ObservedObject var store: Store

    var body: some View {
        PanelSection {
            SectionLabel(title: "Claude sessions", trailing: sessionCountLabel(store.sessions))
            if let snap = store.restorable {
                RestoreBanner(store: store, snapshot: snap)
            }
            if store.sessions.isEmpty {
                Text("No live sessions").font(Fonts.small).foregroundColor(Palette.dim)
            }
            VStack(spacing: 1) {
                ForEach(store.sessions) { s in
                    SessionRow(store: store, session: s)
                }
            }
        }
    }
}

/// A session's clickable row, with the handoff or move action under it when one applies.
private struct SessionRow: View {
    @ObservedObject var store: Store
    let session: Session

    var body: some View {
        HoverRow(action: { TerminalFocus.focus(session) }) {
            VStack(alignment: .leading, spacing: 2) {
                SessionLine(session: session, account: store.accountLabel(session), asking: store.questions[session.id] != nil, now: store.now)
                if let agents = store.subagents[session.id] {
                    detail(Text("\(agents.count) subagent\(agents.count == 1 ? "" : "s") running"), color: Palette.busy)
                    ForEach(agents.prefix(4), id: \.agentId) { a in
                        let stage = store.subagentStages[a.agentId].map { " · " + $0.summary } ?? ""
                        Text(a.description + stage)
                            .font(Fonts.small)
                            .foregroundColor(Palette.busy.opacity(0.75))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.leading, 24)
                    }
                    if agents.count > 4 {
                        detail(Text("and \(agents.count - 4) more"), color: Palette.dim)
                    }
                }
                if let stage = store.stages[session.id], !stage.summary.isEmpty {
                    Text(stage.summary)
                        .font(Fonts.small)
                        .foregroundColor(session.status == .busy ? Palette.busy.opacity(0.8) : Palette.dim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 14)
                }
                if let claim = store.claims[session.id] {
                    Text(claim)
                        .font(Fonts.small)
                        .foregroundColor(Palette.dim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 14)
                }
                if let q = store.questions[session.id] {
                    detail(Text("asks: \(q)"), color: Palette.warn)
                }
                if let why = store.waitReasons[session.id] {
                    detail(Text(why.summary), color: Palette.warn)
                }
            }
        }
        .help(session.cwd + (session.model.map { "\n\($0)" + (session.effort.map { ", effort \($0)" } ?? "") } ?? ""))
        handoff
        if store.handoffStatus[session.id] == nil, let target = store.moveTarget(session) {
            moveButton(to: target)
        }
    }

    private func detail(_ text: Text, color: Color) -> some View {
        text
            .font(Fonts.small)
            .foregroundColor(color)
            .lineLimit(2)
            .truncationMode(.tail)
            .padding(.leading, 14)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var handoff: some View {
        if let status = store.handoffStatus[session.id] {
            Text(status)
                .font(Fonts.small)
                .foregroundColor(Palette.busy)
                .lineLimit(2)
                .padding(.leading, 20)
                .fixedSize(horizontal: false, vertical: true)
        } else if store.handedOff.contains(String(session.id.prefix(8))) {
            Text(handedOffNote)
                .font(Fonts.small)
                .foregroundColor(Palette.faint)
                .padding(.leading, 20)
        } else if let r = session.ctxRemaining, r <= Handoff.offerBelowRemaining, !session.isBackground {
            if let agents = store.subagents[session.id], !agents.isEmpty {
                relayHandoff(agents.count)
            } else {
                Button("Hand off to a new session") { store.handoff(session) }
                    .controlSize(.small)
                    .padding(.leading, 20)
                    .help("Asks this session to write a handoff, then opens a new session with the same folder, account, model and effort that continues from it. This session stays open.")
            }
        }
    }

    @State private var confirmingRelay = false

    /// With subagents running, the handoff keeps this session open as a relay, so it asks first.
    @ViewBuilder
    private func relayHandoff(_ count: Int) -> some View {
        let agents = "\(count) subagent\(count == 1 ? "" : "s")"
        if confirmingRelay {
            VStack(alignment: .leading, spacing: 4) {
                Text("This session stays open, starts nothing new, and forwards its \(agents)' results to the new one. Their files stay off-limits there until each result arrives.")
                    .font(Fonts.small)
                    .foregroundColor(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button("Hand off and relay") {
                        confirmingRelay = false
                        store.handoff(session, relay: true)
                    }
                    Button("Cancel") { confirmingRelay = false }
                }
                .controlSize(.small)
            }
            .padding(.leading, 20)
        } else {
            Button("Hand off · relay \(agents)") { confirmingRelay = true }
                .controlSize(.small)
                .padding(.leading, 20)
                .help("Opens a new session for new work now. This one finishes its \(agents) and forwards each result to it.")
        }
    }

    private var handedOffNote: String {
        if let agents = store.subagents[session.id] {
            return "Handed off; relaying: \(agents.count) subagent\(agents.count == 1 ? "" : "s") still running."
        }
        return store.relayed.contains(String(session.id.prefix(8)))
            ? "Relay done: subagent results forwarded. You can close this tab."
            : "Handed off; you can close this tab once it says it is done."
    }

    private func moveButton(to target: Profile) -> some View {
        let seen = Move.seen(store.accounts.key(of: target), store.usage)
        let mine = store.accountLabel(session)
        let theirs = store.accountLabel(target)
        let help = "\(mine) is near its usage limit. Exits this session and resumes the same conversation on the \(target.name) profile (\(theirs)) in a new Ghostty tab, same folder, model and effort. Only when the session is between turns."
        return Button("Continue on \(theirs)" + (seen ? "" : " (limits not seen)")) { store.move(session, to: target) }
            .controlSize(.small)
            .padding(.leading, 20)
            .help(help + (seen ? "" : " \(theirs) has not reported its limits yet; an account that is already out never does, so check it has room."))
    }
}

private struct SessionLine: View {
    let session: Session
    /// The account this session runs on, which can differ from its profile's current sign-in.
    let account: String
    let asking: Bool
    let now: Date

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(statusColor).frame(width: 6, height: 6)
            Text(session.name)
                .font(Fonts.body)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundColor(session.isBackground ? Palette.dim : Palette.text)
            Spacer(minLength: 4)
            if session.status == .waiting {
                Pill(text: "waiting \(ago(session.statusSince, now: now))", color: Palette.warn)
            } else if asking {
                Pill(text: "your turn \(ago(session.statusSince, now: now))", color: Palette.warn)
            }
            Text(session.profile.tag)
                .font(Fonts.label)
                .tracking(0.5)
                .foregroundColor(Palette.faint)
                .frame(width: 26)
                .help("\(session.profile.name) profile, on \(account)")
            ContextMeter(remaining: session.ctxRemaining)
        }
    }

    private var statusColor: Color {
        switch session.status {
        case .waiting: return Palette.warn
        case .busy, .shell: return Palette.busy
        case .idle, .unknown: return Palette.faint
        }
    }
}

private struct ContextMeter: View {
    let remaining: Double?

    var body: some View {
        if let r = remaining {
            // Show how much context is used, not how much is left: a bar that fills up and a
            // number that grows read the same way as the usage limits. Colours still follow `remaining`.
            let used = min(max(100 - r, 0), 100)
            let color = color(for: r)
            HStack(spacing: 4) {
                Bar(fraction: used / 100, color: color, height: 3).frame(width: 28)
                Text("\(Int(used.rounded()))%")
                    .font(Fonts.numSmall)
                    .foregroundColor(color)
                    .frame(width: 26, alignment: .trailing)
            }
            .help("Context used (\(Int(r.rounded()))% left)")
        } else {
            Text("·").font(Fonts.numSmall).foregroundColor(Palette.faint).frame(width: 58, alignment: .trailing)
        }
    }

    private func color(for remaining: Double) -> Color {
        if remaining <= Config.ctxCriticalRemaining { return Palette.bad }
        if remaining <= Config.ctxWarnRemaining { return Palette.warn }
        return Palette.dim
    }
}
