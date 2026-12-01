import SwiftUI

struct UsageSection: View {
    @ObservedObject var store: Store

    var body: some View {
        PanelSection {
            SectionLabel(title: "Usage")
            VStack(spacing: 8) {
                ForEach(store.accounts.groups, id: \.key) { g in
                    UsageRow(store: store, account: g, usage: store.usage.first { $0.account.key == g.key })
                }
                ForEach(store.accounts.splitProfiles, id: \.profile) { split in
                    Text(AccountMap.splitNote(split.profile, split.accounts))
                        .font(Fonts.small)
                        .foregroundColor(Palette.warn)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 6)
        }
    }
}

private struct UsageRow: View {
    @ObservedObject var store: Store
    let account: AccountGroup
    let usage: AccountUsage?

    var body: some View {
        // The account gets a full-width line: emails often share their first letters, so cutting one
        // to fit the narrow column leaves two accounts that look the same.
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(account.label)
                    .font(Fonts.bodyMedium)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(account.tags)
                    .font(Fonts.small)
                    .foregroundColor(Palette.faint)
                    .lineLimit(1)
                    .layoutPriority(-1)
                Spacer(minLength: 0)
            }
            .help("\(account.label): profiles \(account.profiles.map(\.name).joined(separator: ", "))")
            meters
        }
    }

    private var meters: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(usage.map { "seen \(ago($0.observedAt, now: store.now)) ago" } ?? "no data yet")
                    .font(Fonts.small)
                    .foregroundColor(Palette.faint)
                if let c = usage?.costToday, c > 0 {
                    Text(String(format: "$%.2f active", c))
                        .font(Fonts.small)
                        .foregroundColor(Palette.faint)
                        .help("Running cost of the sessions active today, each since it started, at API list prices. An estimate from Claude Code, not a bill.")
                }
            }
            .frame(width: 84, alignment: .leading)
            ForEach(UsageWindow.allCases, id: \.self) { window in
                UsageWindowMeter(
                    name: window.rawValue,
                    window: usage?[window],
                    eta: usage.flatMap { store.limitETA($0, window) },
                    now: store.now
                )
            }
        }
    }
}

private struct UsageWindowMeter: View {
    let name: String
    let window: RateWindow?
    /// When the recent rate would hit the limit before the window resets.
    let eta: Date?
    let now: Date

    var body: some View {
        let live = window.flatMap { $0.resetsAt > now ? $0 : nil }
        let used = live?.usedPercent ?? 0
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(name).font(Fonts.small).foregroundColor(Palette.dim)
                Spacer(minLength: 2)
                Text(live.map { "\(Int($0.usedPercent))%" } ?? "—").font(Fonts.num)
            }
            Bar(fraction: used / 100, color: Palette.load(used, warnAt: PanelThresholds.usageCaution, badAt: Config.usageWarnUsed))
            if let eta {
                Text("limit ~\(clockTime(eta))")
                    .font(Fonts.small.weight(.semibold))
                    .foregroundColor(Palette.warn)
                    .lineLimit(1)
                    .help("At the recent rate this window reaches 100% at \(clockTime(eta)), before it resets in \(live.map { until($0.resetsAt, now: now) } ?? "?")")
            } else {
                Text(live.map { "resets \(until($0.resetsAt, now: now))" } ?? "reset")
                    .font(Fonts.small)
                    .foregroundColor(Palette.faint)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
