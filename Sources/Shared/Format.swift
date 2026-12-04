import Foundation

func ago(_ date: Date, now: Date) -> String {
    let s = max(0, Int(now.timeIntervalSince(date)))
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h" }
    return "\(s / 86400)d"
}

func until(_ date: Date, now: Date) -> String {
    let s = Int(date.timeIntervalSince(now))
    if s <= 0 { return "now" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h \((s % 3600) / 60)m" }
    return "\(s / 86400)d \((s % 86400) / 3600)h"
}

enum ModelName {
    static func of(_ m: StatusFeed.Model?) -> String? {
        m?.displayName ?? m?.id.map(short)
    }

    /// "claude-opus-5-5" -> "Opus 5.5", "claude-haiku-4-5-20251001" -> "Haiku 4.5", "sonnet" -> "Sonnet".
    static func short(_ id: String) -> String {
        let parts = id.split(separator: "-").map(String.init).filter { $0 != "claude" }
        guard let family = parts.first else { return id }
        // A trailing date stamp (8 digits) is a snapshot id, not part of the version.
        let version = parts.dropFirst().filter { $0.count < 8 && $0.allSatisfy(\.isNumber) }
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version.joined(separator: "."))
    }
}
