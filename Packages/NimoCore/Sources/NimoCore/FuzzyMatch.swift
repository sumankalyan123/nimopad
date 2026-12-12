/// Command-palette matching: every query character must appear in order in the candidate.
/// Higher scores for matches at word starts, consecutive runs, and early positions.
public enum FuzzyMatch {
    /// Returns a score, or nil when `query` doesn't match `candidate`. Case-insensitive.
    public static func score(_ query: String, _ candidate: String) -> Int? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !q.isEmpty else { return 0 }
        let c = Array(candidate.lowercased())
        let original = Array(candidate)
        var score = 0
        var qi = 0
        var previousMatch = -2
        for (ci, char) in c.enumerated() where qi < q.count && char == q[qi] {
            let atWordStart = ci == 0 || !original[ci - 1].isLetter || (original[ci].isUppercase && original[ci - 1].isLowercase)
            score += 1
            if atWordStart { score += 8 }
            if ci == previousMatch + 1 { score += 5 }
            score -= min(ci, 20) / 4
            previousMatch = ci
            qi += 1
        }
        guard qi == q.count else { return nil }
        if candidate.lowercased().hasPrefix(query.lowercased()) { score += 20 }
        return score
    }

    /// Character offsets in `candidate` that `query` matched (for highlighting), or nil.
    /// Uses the same left-to-right rule as `score`.
    public static func matchedOffsets(_ query: String, _ candidate: String) -> [Int]? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !q.isEmpty else { return [] }
        var offsets: [Int] = []
        var qi = 0
        // Walk the original characters so offsets line up with what is drawn.
        for (ci, char) in candidate.enumerated() where qi < q.count && char.lowercased() == String(q[qi]) {
            offsets.append(ci)
            qi += 1
        }
        return qi == q.count ? offsets : nil
    }
}
