import Foundation

/// `dekhrekh progress 60 "merging #395"`: a session records how far it is through what the user
/// last asked, for the office and `dekhrekh sessions`. It counts until the user's next prompt.
func runProgress(args: [String]) -> Never {
    let statusline = SessionReader.readStatusline()
    let sessions = SessionReader.readSessions(statusline: statusline, includeStale: true)
    guard let me = Claims.callingSession(among: sessions) else {
        FileHandle.standardError.write("dekhrekh progress: run this from inside a Claude session (its shell tool)\n".data(using: .utf8)!)
        exit(2)
    }
    if args.first == "--clear" {
        Progress.clear(sessionId: me.id)
        print("cleared the progress of \(me.name)")
        exit(0)
    }
    guard let first = args.first, let n = Int(first.replacingOccurrences(of: "%", with: "")), (0...100).contains(n) else {
        FileHandle.standardError.write("usage: dekhrekh progress <0-100> [\"<what is done or next>\"]   or   dekhrekh progress --clear\n".data(using: .utf8)!)
        exit(2)
    }
    let note = args.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespaces)
    do {
        try Progress.write(ReportedProgress(percent: n, note: note.isEmpty ? nil : note, at: Date()), sessionId: me.id)
    } catch {
        FileHandle.standardError.write("dekhrekh progress: \(error.localizedDescription)\n".data(using: .utf8)!)
        exit(1)
    }
    print("\(me.name): \(n)%" + (note.isEmpty ? "" : " - \(note)"))
    exit(0)
}
