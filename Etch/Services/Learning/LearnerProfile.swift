import Foundation

// What the iPad has learned about the writer's math and science: the techniques their problems use ("chain rule",
// "stoichiometry"), and whether they kept or erased the worked steps that named them. Sent to the reader as a short
// note, so a Calc I writer is told "power rule" at each step and a Calc II writer isn't.
struct LearnerProfile: Codable, Equatable, Sendable {
    static let currentVersion = 1
    // The note lists this many skills of each standing, most recent first; the reader needs a gist, not a ledger.
    static let noteLimit = 12
    // Past this many skills the least recently seen are dropped.
    static let skillLimit = 200

    struct Skill: Codable, Equatable, Sendable {
        // Problems whose solution used it.
        var seen = 0
        // Times a worked step named it on the page.
        var explained = 0
        // Of those, steps left on the page, and steps erased soon after they were written.
        var kept = 0
        var erased = 0
        var lastSeen: Date?
    }

    enum Standing: Equatable {
        // Erased its explanations at least as often as kept them.
        case knows
        // Kept an explanation of it, or was shown one and hasn't said either way.
        case learning
        // Only met in a problem.
        case met
    }

    var version = LearnerProfile.currentVersion
    var skills: [String: Skill] = [:]
    var updatedAt: Date?

    // "Chain Rule " and "chain  rule" are one skill; empty or overlong names aren't skills.
    static func name(_ raw: String) -> String? {
        let words = raw.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty || words.count > 40 ? nil : words
    }

    mutating func saw(_ names: [String], at date: Date) {
        update(names, at: date) { $0.seen += 1 }
    }

    mutating func explained(_ names: [String], at date: Date) {
        update(names, at: date) { $0.explained += 1 }
    }

    mutating func kept(_ names: [String], at date: Date) {
        update(names, at: date) { $0.kept += 1 }
    }

    mutating func erased(_ names: [String], at date: Date) {
        update(names, at: date) { $0.erased += 1 }
    }

    private mutating func update(_ names: [String], at date: Date, _ change: (inout Skill) -> Void) {
        let names = Set(names.compactMap(Self.name))
        guard !names.isEmpty else { return }
        for name in names {
            var skill = skills[name] ?? Skill()
            change(&skill)
            skill.lastSeen = max(skill.lastSeen ?? date, date)
            skills[name] = skill
        }
        updatedAt = date
        if skills.count > Self.skillLimit {
            let oldest = skills.sorted { ($0.value.lastSeen ?? .distantPast) < ($1.value.lastSeen ?? .distantPast) }
            for (name, _) in oldest.prefix(skills.count - Self.skillLimit) { skills[name] = nil }
        }
    }

    func standing(_ name: String) -> Standing? {
        guard let key = Self.name(name), let skill = skills[key] else { return nil }
        if skill.erased > 0, skill.erased >= skill.kept { return .knows }
        if skill.kept > 0 || skill.explained > 0 { return .learning }
        return .met
    }

    // Every device's part of the profile together: counts add up, the latest sighting wins.
    static func merged(_ parts: [LearnerProfile]) -> LearnerProfile {
        var merged = LearnerProfile()
        for part in parts {
            for (name, skill) in part.skills {
                var total = merged.skills[name] ?? Skill()
                total.seen += skill.seen
                total.explained += skill.explained
                total.kept += skill.kept
                total.erased += skill.erased
                if let seen = skill.lastSeen { total.lastSeen = max(total.lastSeen ?? seen, seen) }
                merged.skills[name] = total
            }
            if let date = part.updatedAt { merged.updatedAt = max(merged.updatedAt ?? date, date) }
        }
        return merged
    }

    // The learner note sent with each read.
    var note: String {
        guard !skills.isEmpty else {
            return "Nothing learned about this writer yet: assume a first-year college student and name each rule."
        }
        func names(_ standing: Standing) -> [String] {
            skills.keys.filter { self.standing($0) == standing }
                .sorted { (skills[$0]?.lastSeen ?? .distantPast, $1) > (skills[$1]?.lastSeen ?? .distantPast, $0) }
                .prefix(Self.noteLimit).map { $0 }
        }
        var parts: [String] = []
        let knows = names(.knows), learning = names(.learning), met = names(.met)
        if !knows.isEmpty { parts.append("Knows well, so don't name it: \(knows.joined(separator: ", ")).") }
        if !learning.isEmpty { parts.append("Still learning, so name it at each step: \(learning.joined(separator: ", ")).") }
        if !met.isEmpty { parts.append("Has met in problems: \(met.joined(separator: ", ")).") }
        parts.append("Judge the writer's level from these; name a rule that isn't listed.")
        return parts.joined(separator: " ")
    }
}
