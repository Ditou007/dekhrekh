import Foundation

/// Who sits at each desk. Each project gets its own employee, so the person working in `shop-api`
/// is the same one every day; a second session in the same project gets a colleague. Subagents are
/// helpers with names of their own.
enum Staff {
    struct Employee {
        let name: String
        let look: Look
        /// What the look was drawn from, so other views can colour things to match.
        let seed: String
        /// The project folder the employee works in.
        let project: String
    }

    private static let names = [
        "Asha", "Ben", "Chen", "Dara", "Eli", "Farah", "Gus", "Hana", "Ivo", "Jun", "Kavya", "Leo",
        "Mira", "Noor", "Omar", "Priya", "Quinn", "Rafa", "Sana", "Tomas", "Uma", "Vik", "Wren", "Ximena",
        "Yusuf", "Zoe", "Arjun", "Bea", "Cyrus", "Devi", "Emil", "Freya", "Gita", "Hugo", "Isla", "Jai",
        "Kofi", "Lena", "Mateo", "Nia",
    ]
    private static let helperNames = [
        "Pip", "Dot", "Kit", "Bo", "Lu", "Rex", "Tay", "Mo", "Ash", "Fin", "Gem", "Jojo", "Nell", "Ozzy",
        "Pax", "Ree", "Sol", "Tig", "Vee", "Zed",
    ]

    /// One employee per session. Sessions in the same project are taken in id order, so the first
    /// keeps the project's own name and the next ones get the names after it.
    static func employees(for sessions: [Session]) -> [String: Employee] {
        let byProject = Dictionary(grouping: sessions) { project(of: $0) }
        var out: [String: Employee] = [:]
        var taken = Set<Int>()
        for (proj, group) in byProject.sorted(by: { $0.key < $1.key }) {
            var index = Int(Look.hash("project:" + proj) % UInt64(names.count))
            for (k, s) in group.sorted(by: { $0.id < $1.id }).enumerated() {
                // Two projects that hash to the same name would look like one person.
                while taken.contains(index) && taken.count < names.count { index = (index + 1) % names.count }
                taken.insert(index)
                let seed = "project:\(proj)#\(k)"
                out[s.id] = Employee(name: names[index], look: Look(seed: seed), seed: seed, project: proj)
            }
        }
        return out
    }

    static func helperName(_ agentId: String) -> String {
        helperNames[Int(Look.hash("agent:" + agentId) % UInt64(helperNames.count))]
    }

    static func project(of s: Session) -> String {
        let name = (s.cwd as NSString).lastPathComponent
        return name.isEmpty ? s.name : name
    }
}
