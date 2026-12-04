import AppKit
import SwiftUI

/// The side wall: CI board, pull-request tray, usage dials, and the two racks (this Mac and the
/// server). Each object has a pixel picture for the glance and plain text for the detail.
struct WallColumn: View {
    static let width: CGFloat = 360

    @ObservedObject var store: Store
    let frame: Int

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                let p = Painter(ctx: ctx, scale: 4)
                let w = Int(size.width / 4) + 1
                let h = Int(size.height / 4) + 1
                p.rect(0, 0, w, h, Office.wallLow)
                p.rect(0, 0, 1, h, Office.trim)
                for y in stride(from: 5, to: h, by: 9) { p.rect(1, y, w, 1, Office.wall.opacity(0.45)) }
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    if !Config.repos.isEmpty {
                        CIBoard(store: store, frame: frame)
                        PRTray(store: store)
                    }
                    UsageDials(store: store)
                    MacRack(store: store, frame: frame)
                    if let card = Config.server { ServerRack(store: store, card: card, frame: frame) }
                }
                .padding(18)
            }
            .scrollIndicators(.never)
        }
    }
}

/// A framed board hung on the wall.
private struct WallObject<Content: View>: View {
    let title: String
    var trailing: String? = nil
    var trailingColor: Color = Office.paperDim
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(Office.title(15))
                Spacer()
                if let trailing {
                    Text(trailing).font(Office.medium(12)).foregroundColor(trailingColor)
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Rectangle().fill(Office.night.opacity(0.97)))
        .overlay(Rectangle().stroke(Office.metal, lineWidth: 3))
        .shadow(color: .black.opacity(0.35), radius: 0, x: 4, y: 4)
    }
}

private struct Lamp: View {
    let color: Color
    var blinking = false
    let frame: Int

    var body: some View {
        Canvas { ctx, _ in
            let p = Painter(ctx: ctx, scale: 2)
            let on = !blinking || (frame / 2) % 2 == 0
            p.rect(1, 0, 4, 6, Office.metal)
            p.rect(0, 1, 6, 4, Office.metal)
            p.rect(1, 1, 4, 4, on ? color : color.opacity(0.3))
            p.rect(1, 1, 1, 1, Color.white.opacity(on ? 0.6 : 0.2))
        }
        .frame(width: 12, height: 12)
    }
}

// MARK: CI

private struct CIBoard: View {
    @ObservedObject var store: Store
    let frame: Int

    var body: some View {
        let failing = store.failureCount
        WallObject(title: "Build board",
                   trailing: failing > 0 ? "\(failing) failing" : (store.ci.isEmpty ? "checking" : "all green"),
                   trailingColor: failing > 0 ? Office.fail : Office.pass) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(store.ci) { repo in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 9) {
                            Lamp(color: color(repo), blinking: repo.running > 0 && repo.failures.isEmpty, frame: frame)
                            Text(repo.label).font(Office.medium(13))
                            Spacer()
                            Text(state(repo)).font(Office.text(11.5)).foregroundColor(Office.paperDim)
                        }
                        ForEach(repo.failures.prefix(2)) { f in
                            Button { NSWorkspace.shared.open(f.url) } label: {
                                Text("\(f.workflow) on \(f.branch)\(f.scheduled ? " (nightly)" : "")")
                                    .font(Office.text(11.5))
                                    .foregroundColor(f.scheduled ? Office.needs : Office.fail)
                                    .lineLimit(1)
                                    .padding(.leading, 21)
                            }
                            .buttonStyle(.plain)
                            .help("Open the failed run on GitHub")
                        }
                    }
                }
            }
        }
    }

    private func color(_ r: RepoCI) -> Color {
        if r.error != nil { return Office.paperFaint }
        if r.failures.contains(where: { !$0.scheduled }) { return Office.fail }
        if !r.failures.isEmpty { return Office.needs }
        return r.running > 0 ? Office.work : Office.pass
    }

    private func state(_ r: RepoCI) -> String {
        if r.error != nil { return "can't read" }
        let parts = [r.running > 0 ? "\(r.running) running" : nil, r.queued > 0 ? "\(r.queued) queued" : nil].compactMap { $0 }
        return parts.isEmpty ? (r.failures.isEmpty ? "passing" : "") : parts.joined(separator: ", ")
    }
}

// MARK: Pull requests

private struct PRTray: View {
    @ObservedObject var store: Store

    var body: some View {
        let mine = store.prs.filter { $0.state.needsYou }
        let others = store.prs.filter { !$0.state.needsYou }
        WallObject(title: "In tray", trailing: !mine.isEmpty ? "\(mine.count) for you" : (others.isEmpty ? "empty" : "\(others.count) open"),
                   trailingColor: mine.isEmpty ? Office.paperDim : Office.needs) {
            HStack(alignment: .top, spacing: 12) {
                Canvas { ctx, _ in
                    let p = Painter(ctx: ctx, scale: 3)
                    p.rect(0, 9, 16, 4, Office.deskFront)
                    p.rect(0, 9, 16, 1, Office.deskEdge)
                    for i in 0..<min(mine.count, 4) {
                        let y = 7 - i * 2
                        p.rect(2 + i, y, 11, 4, Office.paper)
                        p.rect(2 + i, y, 11, 1, Office.paperDim)
                        p.rect(7 + i, y + 1, 1, 1, Office.fail)
                    }
                }
                .frame(width: 48, height: 39)
                VStack(alignment: .leading, spacing: 5) {
                    if mine.isEmpty && others.isEmpty {
                        Text("No open pull requests.").font(Office.text(12)).foregroundColor(Office.paperDim)
                    }
                    ForEach(mine.prefix(5) + others.prefix(max(0, 6 - mine.count))) { pr in
                        Button { NSWorkspace.shared.open(pr.url) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(pr.title).font(Office.medium(12)).lineLimit(1)
                                    .foregroundColor(pr.state.needsYou ? Office.paper : Office.paperDim)
                                Text("\(pr.repo) #\(pr.number), \(pr.state.label)")
                                    .font(Office.text(11)).foregroundColor(pr.state == .failing ? Office.fail : Office.paperDim)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("Open on GitHub")
                    }
                }
            }
        }
    }
}

// MARK: Usage

private struct UsageDials: View {
    @ObservedObject var store: Store

    var body: some View {
        WallObject(title: "Usage limits") {
            if store.usage.isEmpty {
                Text("No limits reported yet.").font(Office.text(12)).foregroundColor(Office.paperDim)
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(store.usage, id: \.account.key) { u in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(u.account.label).font(Office.medium(12.5)).foregroundColor(Office.paperDim).lineLimit(1)
                            Spacer()
                            if u.costToday > 0 {
                                Text(String(format: "$%.2f today", u.costToday)).font(Office.text(11)).foregroundColor(Office.paperFaint)
                                    .help("Running cost of sessions active today, at API prices: an estimate, not a bill")
                            }
                        }
                        HStack(spacing: 14) {
                            ForEach(UsageWindow.allCases, id: \.self) { w in
                                dial(u, w)
                            }
                        }
                    }
                }
            }
        }
    }

    private func dial(_ u: AccountUsage, _ window: UsageWindow) -> some View {
        let live = u[window].flatMap { $0.resetsAt > store.now ? $0 : nil }
        let used = live?.usedPercent ?? 0
        let color = used >= 90 ? Office.fail : (used >= Config.usageWarnUsed ? Office.needs : Office.pass)
        let eta = store.limitETA(u, window)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .bottom, spacing: 6) {
                PixelNumber(text: "\(Int(used.rounded()))", color: color, scale: 4)
                Text("% of \(window.rawValue)").font(Office.text(11)).foregroundColor(Office.paperFaint)
            }
            Canvas { ctx, size in
                let p = Painter(ctx: ctx, scale: 3)
                let cells = 12
                for i in 0..<cells {
                    let on = Double(i) < used / 100 * Double(cells)
                    p.rect(i * 4, 0, 3, 4, on ? color : Office.metal)
                }
            }
            .frame(width: 141, height: 12)
            Text(eta.map { "hits 100% at \(clockTime($0))" } ?? (live.map { "resets in \(until($0.resetsAt, now: store.now))" } ?? "reset"))
                .font(Office.text(11))
                .foregroundColor(eta == nil ? Office.paperDim : Office.needs)
        }
    }
}

// MARK: Racks

private struct RackPicture: View {
    let blades: [Color?]
    let frame: Int

    var body: some View {
        Canvas { ctx, _ in
            let p = Painter(ctx: ctx, scale: 3)
            let n = max(blades.count, 3)
            p.rect(0, 0, 16, n * 4 + 3, Office.metal)
            p.rect(1, 1, 14, n * 4 + 1, Office.night)
            for i in 0..<n {
                let y = 2 + i * 4
                p.rect(2, y, 12, 3, Office.metalLight)
                let c = i < blades.count ? blades[i] : nil
                if let c {
                    // Activity lights flicker at their own pace.
                    p.rect(3, y + 1, 1, 1, c)
                    p.rect(5, y + 1, 1, 1, (frame + i * 3) % 5 < 2 ? c.opacity(0.4) : c)
                } else {
                    p.rect(3, y + 1, 1, 1, Office.night)
                }
                p.rect(8, y + 1, 5, 1, Office.metal)
            }
        }
        .frame(width: 48, height: CGFloat(max(blades.count, 3) * 4 + 3) * 3)
    }
}

private struct Meter: View {
    let name: String
    let fraction: Double
    let color: Color
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Text(name).font(Office.text(11.5)).foregroundColor(Office.paperDim).lineLimit(1).frame(width: 52, alignment: .leading)
            Canvas { ctx, size in
                let p = Painter(ctx: ctx, scale: 2)
                let cells = Int(size.width / 6)
                for i in 0..<cells {
                    p.rect(i * 3, 0, 2, 4, Double(i) < fraction * Double(cells) ? color : Office.metal)
                }
            }
            .frame(height: 8)
            Text(value).font(Office.text(11.5)).foregroundColor(Office.paper).lineLimit(1).fixedSize()
        }
    }
}

private struct MacRack: View {
    @ObservedObject var store: Store
    let frame: Int

    var body: some View {
        let m = store.memory
        let pct = m.map { $0.totalBytes > 0 ? Double($0.usedBytes) / Double($0.totalBytes) * 100 : 0 } ?? 0
        let color = pct >= Config.memoryWarnUsed ? Office.fail : (pct >= PanelThresholds.memoryCaution ? Office.needs : Office.pass)
        WallObject(title: "This Mac", trailing: store.memoryHot || store.swapHot ? "tight" : "fine",
                   trailingColor: store.memoryHot || store.swapHot ? Office.fail : Office.pass) {
            HStack(alignment: .top, spacing: 12) {
                RackPicture(blades: [color, store.swapHot ? Office.fail : Office.pass,
                                     store.dockerVMBytes != nil ? Office.work : nil], frame: frame)
                VStack(alignment: .leading, spacing: 6) {
                    if let m {
                        Meter(name: "memory", fraction: pct / 100, color: color,
                              value: "\(formatBytes(m.usedBytes)) / \(formatBytes(m.totalBytes))")
                        Meter(name: "swap", fraction: min(Double(m.swapUsedBytes) / Double(max(Config.swapWarnBytes, 1)), 1),
                              color: store.swapHot ? Office.fail : Office.pass, value: formatBytes(m.swapUsedBytes))
                    }
                    Text(store.dockerVMBytes.map { "Docker running, \(formatBytes($0))" } ?? "Docker not running")
                        .font(Office.text(11.5)).foregroundColor(Office.paperDim)
                    Text("Up \(formatDuration(store.macState.uptime)), pressure \(store.macState.pressure.label)")
                        .font(Office.text(11.5))
                        .foregroundColor(store.macState.pressure == .normal ? Office.paperDim : Office.needs)
                    if !store.macState.restartReasons.isEmpty {
                        Text("A restart would help: " + store.macState.restartReasons.joined(separator: ", "))
                            .font(Office.text(11.5)).foregroundColor(Office.needs)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !store.topApps.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(store.topApps.prefix(5)) { app in
                        HStack {
                            Text(app.name).font(Office.text(11.5)).foregroundColor(Office.paperDim).lineLimit(1)
                            Spacer()
                            Text(formatBytes(app.bytes)).font(Office.text(11.5)).foregroundColor(Office.paper)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }
}

private struct ServerRack: View {
    @ObservedObject var store: Store
    let card: ServerCard
    let frame: Int

    var body: some View {
        WallObject(title: card.title, trailing: verdict.0, trailingColor: verdict.1) {
            if let h = store.homelab {
                HStack(alignment: .top, spacing: 12) {
                    RackPicture(blades: h.guests.prefix(8).map { g in
                        g.running ? Office.pass : (card.parked.contains(g.name) ? nil : Office.fail)
                    }, frame: frame)
                    VStack(alignment: .leading, spacing: 6) {
                        Meter(name: "memory", fraction: h.memPct / 100,
                              color: h.memPct >= Config.memoryWarnUsed ? Office.fail : Office.pass,
                              value: String(format: "%.0f / %.0fG", h.memUsedGB, h.memTotalGB))
                        Meter(name: "load", fraction: min(h.loadPct / 100, 1),
                              color: h.loadPct >= PanelThresholds.loadMax ? Office.fail : Office.pass,
                              value: String(format: "%.1f", h.load1))
                        if let t = h.tempC {
                            Meter(name: "temp", fraction: min(t / 100, 1),
                                  color: t >= card.tempBadC ? Office.fail : (t >= card.tempWarnC ? Office.needs : Office.pass),
                                  value: "\(Int(t))°C")
                        }
                        ForEach(h.guests.prefix(8)) { g in
                            HStack(spacing: 6) {
                                Rectangle().fill(g.running ? Office.pass : (card.parked.contains(g.name) ? Office.paperFaint : Office.fail))
                                    .frame(width: 6, height: 6)
                                Text(g.name).font(Office.text(11.5)).foregroundColor(Office.paperDim).lineLimit(1)
                                Spacer()
                                if g.running {
                                    Text(String(format: "%.1f / %.0fG", g.memGB, g.maxMemGB)).font(Office.text(11)).foregroundColor(Office.paperFaint)
                                }
                            }
                        }
                        let up = h.guests.filter(\.running)
                        Text("\(up.count) of \(h.guests.count) guests up" + (h.guestsDown.isEmpty ? "" : ", down: " + h.guestsDown.joined(separator: ", ")))
                            .font(Office.text(11.5))
                            .foregroundColor(h.guestsDown.isEmpty ? Office.paperDim : Office.fail)
                    }
                }
            } else {
                Text(store.homelabError.map { "Unreachable: \($0)" } ?? "Checking…")
                    .font(Office.text(12)).foregroundColor(store.homelabError == nil ? Office.paperDim : Office.needs)
            }
        }
    }

    private var verdict: (String, Color) {
        guard let h = store.homelab else { return (store.homelabError == nil ? "" : "unreachable", Office.needs) }
        if !h.guestsDown.isEmpty { return ("\(h.guestsDown.count) down", Office.fail) }
        if (h.tempC ?? 0) >= card.tempBadC { return ("hot", Office.fail) }
        if store.homelabHot { return ("struggling", Office.fail) }
        return ("healthy", Office.pass)
    }
}
