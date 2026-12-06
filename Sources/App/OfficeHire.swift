import AppKit
import SwiftUI

/// What to start a new session with.
struct HireRequest {
    let cwd: String
    let profile: Profile
    /// A Claude Code model alias ("opus", "sonnet", "haiku"); nil keeps the profile's default.
    let model: String?
    let effort: String?
    let task: String

    /// The shell command typed into the new tab: the profile's launch command with the task as
    /// its first prompt.
    var command: String {
        var cmd = profile.launch
        if let model { cmd += " --model \(Shell.quote(model))" }
        if let effort { cmd += " --effort \(Shell.quote(effort))" }
        let t = task.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { cmd += " " + Shell.quote(t) }
        return cmd
    }
}

/// The hire form's starting values: empty from the hire desk, or a card's text.
struct HireDraft: Identifiable {
    let id = UUID()
    var task: String = ""
    var card: UUID?
}

enum HireFolders {
    private static let key = "hireFolders"
    static let keep = 8

    /// Folders sessions are in now, then folders hired into before, most recent first.
    static func choices(sessions: [Session]) -> [String] {
        let recent = UserDefaults.standard.stringArray(forKey: key) ?? []
        var seen = Set<String>()
        return (sessions.map(\.cwd) + recent).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func remember(_ cwd: String) {
        let recent = [cwd] + (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { $0 != cwd }
        UserDefaults.standard.set(Array(recent.prefix(keep)), forKey: key)
    }
}

struct HireSheet: View {
    @ObservedObject var store: Store
    let draft: HireDraft
    @Environment(\.dismiss) private var dismiss

    @ViewState private var folder = ""
    @ViewState private var profileName = ""
    @ViewState private var model = "default"
    @ViewState private var effort = "default"
    @ViewState private var task = ""

    private static let models = ["default", "opus", "sonnet", "haiku"]
    private static let efforts = ["default", "low", "medium", "high", "xhigh", "max"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Hire someone").font(Office.title(18))
            Text("Opens a new Ghostty tab running Claude Code in the folder, with the task as its first prompt.")
                .font(Office.text(12)).foregroundColor(Office.paperDim)

            field("Project folder") {
                HStack {
                    Picker("", selection: $folder) {
                        ForEach(folders, id: \.self) { f in Text(display(f)).tag(f) }
                    }
                    .labelsHidden()
                    Button("Choose…") { chooseFolder() }
                }
            }
            field("Account") {
                Picker("", selection: $profileName) {
                    ForEach(Config.profiles, id: \.name) { p in Text(accountLine(p)).tag(p.name) }
                }
                .labelsHidden()
            }
            HStack(spacing: 18) {
                field("Model") {
                    Picker("", selection: $model) { ForEach(Self.models, id: \.self) { Text($0.capitalized).tag($0) } }
                        .labelsHidden().frame(width: 150)
                }
                field("Effort") {
                    Picker("", selection: $effort) { ForEach(Self.efforts, id: \.self) { Text($0.capitalized).tag($0) } }
                        .labelsHidden().frame(width: 150)
                }
            }
            field("Task") {
                TextEditor(text: $task)
                    .font(Office.text(13))
                    .frame(minHeight: 110)
                    .scrollContentBackground(.hidden)
                    .background(Office.wallLow)
                    .overlay(Rectangle().stroke(Office.metal, lineWidth: 2))
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Hire") { hire() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(folder.isEmpty || profile == nil)
            }
        }
        .padding(22)
        .frame(width: 560)
        .background(Office.night)
        .foregroundColor(Office.paper)
        .environment(\.colorScheme, .dark)
        .onAppear {
            task = draft.task
            folder = folders.first ?? ""
            profileName = suggestedProfile?.name ?? Config.profiles.first?.name ?? ""
        }
    }

    private var folders: [String] {
        let all = HireFolders.choices(sessions: store.sessions)
        return folder.isEmpty || all.contains(folder) ? all : [folder] + all
    }

    private var profile: Profile? { Config.profiles.first { $0.name == profileName } }

    /// The profile whose account has used the least of its 5-hour limit.
    private var suggestedProfile: Profile? {
        Config.profiles.min { Move.used(store.accounts.key(of: $0), store.usage) < Move.used(store.accounts.key(of: $1), store.usage) }
    }

    private func accountLine(_ p: Profile) -> String {
        let key = store.accounts.key(of: p)
        let used = Move.seen(key, store.usage) ? String(format: ", %.0f%% of 5h used", Move.used(key, store.usage)) : ""
        let best = p.name == suggestedProfile?.name && Config.profiles.count > 1 ? "  (most room)" : ""
        return "\(store.accountLabel(p)) · \(p.name)\(used)\(best)"
    }

    private func display(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    private func field<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(Office.medium(12)).foregroundColor(Office.paperDim)
            content()
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if !folder.isEmpty { panel.directoryURL = URL(fileURLWithPath: folder) }
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }

    private func hire() {
        guard let profile else { return }
        HireFolders.remember(folder)
        store.hire(HireRequest(cwd: folder, profile: profile,
                               model: model == "default" ? nil : model,
                               effort: effort == "default" ? nil : effort,
                               task: task), card: draft.card)
        dismiss()
    }
}

/// The free desk at the end of the row: click it to hire, or drop a task card on it.
struct HireDesk: View {
    @ObservedObject var store: Store
    let scale: CGFloat
    @ViewState private var hovering = false
    @ViewState private var targeted = false

    var body: some View {
        VStack(spacing: 8) {
            Canvas { ctx, _ in
                let p = Painter(ctx: ctx, scale: scale)
                p.rect(4, 37, 40, 2, Color.black.opacity(0.22))
                p.rect(18, 13, 12, 1, Office.chair)                 // empty chair
                p.rect(17, 14, 14, 12, Office.chair)
                p.rect(3, 24, 42, 1, Office.deskEdge)
                p.rect(3, 25, 42, 2, Office.deskTop)
                p.rect(4, 27, 40, 9, Office.deskFront)
                p.rect(22, 29, 4, 1, Office.deskEdge)
                p.rect(5, 36, 2, 2, Office.deskFront)
                p.rect(41, 36, 2, 2, Office.deskFront)
                p.rect(5, 23, 5, 1, Office.metal)                   // lamp, off
                p.rect(7, 17, 1, 6, Office.metalLight)
                p.rect(5, 15, 5, 2, Office.metalLight)
                p.rect(30, 20, 9, 4, Office.paper)                  // a "help wanted" sign
                p.rect(31, 21, 7, 1, Office.paperFaint)
                p.rect(31, 22, 5, 1, Office.paperFaint)
            }
            .frame(width: CGFloat(DeskScene.size.w) * scale, height: CGFloat(DeskScene.size.h) * scale)
            .opacity(hovering || targeted ? 1 : 0.75)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .bold))
                    Text("Hire someone").font(Office.title(15))
                }
                Text(store.hireNote ?? (targeted ? "Drop to hire someone for this task" : "Start a new session with a task"))
                    .font(Office.text(12)).foregroundColor(store.hireNote == nil ? Office.paperDim : Office.work).lineLimit(2)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4).fill(Office.night.opacity(0.97)))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(targeted ? Office.work : Office.metal,
                                                               style: StrokeStyle(lineWidth: 2, dash: [5, 4])))
        }
        .contentShape(Rectangle())
        .onTapGesture { store.hireDraft = HireDraft() }
        .onHover { hovering = $0 }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first.flatMap(UUID.init(uuidString:)),
                  let card = store.board.first(where: { $0.id == id }) else { return false }
            store.hireDraft = HireDraft(task: card.text, card: card.id)
            return true
        } isTargeted: { targeted = $0 }
        .help("Open a new Claude Code session in a project, on the account with the most room.")
    }
}
