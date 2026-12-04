import SwiftUI
import UniformTypeIdentifiers

/// A task on the office board: something you want done, and who it went to.
struct BoardCard: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case todo, queued, assigned, done }

    var id = UUID()
    var text: String
    var status: Status = .todo
    /// The session it went to, and that session's employee name at the time.
    var sessionId: String?
    var who: String?
    var assignedAt: Date?
    var doneAt: Date?
    /// The session has been seen working on it, so going idle afterwards means it finished.
    var sawBusy = false
    /// Why it is where it is: "waiting for Ben to finish", "could not find its tab".
    var note: String?
}

/// A hire started from the office, waiting for its session to appear so a card can follow it.
struct PendingHire {
    let cwd: String
    let at: Date
    let cardId: UUID?
}

/// The board, kept in the state folder so it survives restarts.
enum BoardFile {
    private static var url: URL { Config.stateDir.appendingPathComponent("office-board.json") }

    static func load() -> [BoardCard] {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? d.decode([BoardCard].self, from: data)) ?? []
    }

    static func save(_ cards: [BoardCard]) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        guard let data = try? e.encode(cards) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

extension Store {
    /// A session can take a new prompt only between turns, and not while it is asking you something.
    /// `shell` is between turns too: the turn ended with background work (helpers, shells) still
    /// running, and the prompt is free.
    func canTakeWork(_ s: Session) -> Bool {
        !s.isBackground && Self.betweenTurns(s) && questions[s.id] == nil
    }

    static func betweenTurns(_ s: Session) -> Bool { s.status == .idle || s.status == .shell }

    func addCard(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        updateBoard { $0.append(BoardCard(text: t)) }
    }

    func deleteCard(_ id: UUID) { updateBoard { $0.removeAll { $0.id == id } } }

    func clearDone() { updateBoard { $0.removeAll { $0.status == .done } } }

    func backToTodo(_ id: UUID) {
        updateBoard { cards in
            guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
            cards[i] = BoardCard(id: cards[i].id, text: cards[i].text)
        }
    }

    func markDone(_ id: UUID) {
        updateBoard { cards in
            guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
            cards[i].status = .done
            cards[i].doneAt = Date()
            cards[i].note = nil
        }
    }

    /// Sends the card to a session as its next prompt, typed into its terminal. A session that is
    /// busy gets it as soon as its turn ends.
    func give(_ id: UUID, to s: Session) {
        let who = Staff.employees(for: sessions)[s.id]?.name ?? s.name
        updateBoard { cards in
            guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
            cards[i].sessionId = s.id
            cards[i].who = who
            cards[i].sawBusy = false
            cards[i].status = .queued
            cards[i].note = canTakeWork(s) ? "sending" : "waiting for \(who) to finish"
        }
        if canTakeWork(s) { send(id, to: s) }
    }

    private func send(_ id: UUID, to s: Session) {
        guard let card = board.first(where: { $0.id == id }) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = GhosttyInput.type(card.text, into: s)
            DispatchQueue.main.async {
                self.updateBoard { cards in
                    guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
                    switch outcome {
                    case .typed:
                        cards[i].status = .assigned
                        cards[i].assignedAt = Date()
                        cards[i].note = nil
                    case .notFound:
                        cards[i] = BoardCard(id: cards[i].id, text: cards[i].text, note: "could not find \(s.name)'s Ghostty tab")
                    case .failed(let why):
                        cards[i] = BoardCard(id: cards[i].id, text: cards[i].text, note: "not sent: \(oneLine(why, max: 80))")
                    }
                }
            }
        }
    }

    /// Starts a new session in a Ghostty tab. With a card, the card follows the new session once
    /// it appears.
    func hire(_ request: HireRequest, card: UUID?) {
        hireNote = "Opening a new tab in \((request.cwd as NSString).lastPathComponent)..."
        if let card {
            updateBoard { cards in
                guard let i = cards.firstIndex(where: { $0.id == card }) else { return }
                cards[i].status = .queued
                cards[i].note = "hiring someone"
            }
        }
        pendingHires.append(PendingHire(cwd: request.cwd, at: Date(), cardId: card))
        let command = request.command
        DispatchQueue.global(qos: .userInitiated).async {
            let err = Handoff.openTab(cwd: request.cwd, command: command)
            DispatchQueue.main.async {
                self.hireNote = err.map { "Could not open a tab: \($0)" }
                if err != nil, let card { self.backToTodo(card) }
            }
        }
    }

    /// Moves cards along after each scan: sends queued ones to sessions that came free, follows
    /// new hires, and marks a card done when its session finished the turn or said 100%.
    func advanceBoard(previous: [Session]) {
        let known = Set(previous.map(\.id))
        var hires = pendingHires.filter { Date().timeIntervalSince($0.at) < 300 }
        var changed = board
        for s in sessions where !known.contains(s.id) {
            guard let h = hires.firstIndex(where: { $0.cwd == s.cwd && (s.startedAt ?? .distantPast) >= $0.at.addingTimeInterval(-5) })
            else { continue }
            if let cardId = hires[h].cardId, let i = changed.firstIndex(where: { $0.id == cardId }) {
                // The task went in as the new session's first prompt.
                changed[i].sessionId = s.id
                changed[i].who = Staff.employees(for: sessions)[s.id]?.name ?? s.name
                changed[i].status = .assigned
                changed[i].assignedAt = Date()
                changed[i].note = nil
            }
            hires.remove(at: h)
        }
        pendingHires = hires

        let byId = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var toSend: [(UUID, Session)] = []
        for i in changed.indices {
            guard let sid = changed[i].sessionId else { continue }
            guard let s = byId[sid] else {
                if changed[i].status != .done {
                    changed[i] = BoardCard(id: changed[i].id, text: changed[i].text, note: "\(changed[i].who ?? "its session") left")
                }
                continue
            }
            switch changed[i].status {
            case .queued where changed[i].note?.hasPrefix("waiting") == true && canTakeWork(s):
                changed[i].note = "sending"
                toSend.append((changed[i].id, s))
            case .assigned:
                if s.status == .busy { changed[i].sawBusy = true }
                let reportedDone = progress[sid].map { $0.source == .reported && $0.percent >= 100 } ?? false
                if (changed[i].sawBusy && Self.betweenTurns(s) && questions[sid] == nil) || reportedDone {
                    changed[i].status = .done
                    changed[i].doneAt = Date()
                } else if questions[sid] != nil {
                    changed[i].note = "asked you something"
                } else if s.status == .waiting {
                    changed[i].note = "waiting for your permission"
                } else {
                    changed[i].note = nil
                }
            default:
                break
            }
        }
        if changed != board { updateBoard { $0 = changed } }
        for (id, s) in toSend { send(id, to: s) }
    }

    func updateBoard(_ change: (inout [BoardCard]) -> Void) {
        var cards = board
        change(&cards)
        guard cards != board else { return }
        board = cards
        let snapshot = cards
        DispatchQueue.global(qos: .utility).async { BoardFile.save(snapshot) }
    }
}

// MARK: Views

/// The task board at the foot of the floor: what you want done, who has it, and what is finished.
struct TaskBoard: View {
    @ObservedObject var store: Store
    let staff: [String: Staff.Employee]
    let now: Date
    @ViewState private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Task board").font(Office.title(15))
                TextField("Add a task, then drag it onto a desk or hire someone for it", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Office.text(13))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Rectangle().fill(Office.wallLow))
                    .overlay(Rectangle().stroke(Office.metal, lineWidth: 2))
                    .onSubmit { store.addCard(draft); draft = "" }
                Button("Add") { store.addCard(draft); draft = "" }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack(alignment: .top, spacing: 14) {
                column("To do", cards: store.board.filter { $0.status == .todo })
                column("With someone", cards: store.board.filter { $0.status == .queued || $0.status == .assigned })
                column("Done", cards: store.board.filter { $0.status == .done }, clear: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Rectangle().fill(Office.night.opacity(0.97)))
        .overlay(Rectangle().stroke(Office.metal, lineWidth: 3))
        .shadow(color: .black.opacity(0.35), radius: 0, x: 4, y: 4)
    }

    private func column(_ title: String, cards: [BoardCard], clear: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title).font(Office.medium(12)).foregroundColor(Office.paperDim)
                Text("\(cards.count)").font(Office.text(11.5)).foregroundColor(Office.paperFaint)
                Spacer()
                if clear && !cards.isEmpty {
                    Button("Clear") { store.clearDone() }.buttonStyle(.plain).font(Office.text(11.5)).foregroundColor(Office.paperFaint)
                }
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(cards) { c in
                        CardView(store: store, card: c, staff: staff, now: now)
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct CardView: View {
    @ObservedObject var store: Store
    let card: BoardCard
    let staff: [String: Staff.Employee]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(card.text).font(Office.text(12.5)).foregroundColor(card.status == .done ? Office.paperDim : Office.paper)
                .lineLimit(3)
                .strikethrough(card.status == .done, color: Office.paperFaint)
            HStack(spacing: 6) {
                if let sid = card.sessionId, let e = staff[sid] {
                    Rectangle().fill(e.look.shirt).frame(width: 7, height: 7)
                }
                Text(meta).font(Office.text(11)).foregroundColor(metaColor).lineLimit(1)
                Spacer(minLength: 4)
                menu
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Rectangle().fill(Office.wallLow))
        .overlay(Rectangle().fill(stripe).frame(width: 3), alignment: .leading)
        .draggable(card.id.uuidString)
    }

    private var meta: String {
        switch card.status {
        case .todo: return card.note ?? "not given to anyone"
        case .queued: return "\(card.who ?? "someone"): \(card.note ?? "queued")"
        case .assigned:
            let since = card.assignedAt.map { " for \(ago($0, now: now))" } ?? ""
            return "\(card.who ?? "someone") on it\(since)" + (card.note.map { ", \($0)" } ?? "")
        case .done: return "\(card.who.map { "\($0), " } ?? "")done \(card.doneAt.map { ago($0, now: now) + " ago" } ?? "")"
        }
    }

    private var metaColor: Color {
        if card.note?.hasPrefix("asked") == true || card.note?.hasPrefix("waiting for your") == true { return Office.needs }
        if card.status == .todo && card.note != nil { return Office.fail }
        return Office.paperFaint
    }

    private var stripe: Color {
        switch card.status {
        case .todo: return Office.paperFaint
        case .queued: return Office.needs
        case .assigned: return Office.work
        case .done: return Office.pass
        }
    }

    private var menu: some View {
        Menu {
            if card.status != .done {
                Menu("Give to") {
                    ForEach(store.sessions.filter { !$0.isBackground }) { s in
                        let name = staff[s.id]?.name ?? s.name
                        Button(name + " (\(s.name))" + (store.canTakeWork(s) ? "" : ", when free")) { store.give(card.id, to: s) }
                    }
                }
                Button("Hire someone for it") { store.hireDraft = HireDraft(task: card.text, card: card.id) }
                Button("Mark done") { store.markDone(card.id) }
            }
            if card.status != .todo { Button("Back to To do") { store.backToTodo(card.id) } }
            if let sid = card.sessionId, let s = store.sessions.first(where: { $0.id == sid }) {
                Button("Go to \(card.who ?? s.name)") { TerminalFocus.focus(s) }
            }
            Divider()
            Button("Delete") { store.deleteCard(card.id) }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 11, weight: .bold)).foregroundColor(Office.paperDim)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}
