import Testing
@testable import NimoCore

@Suite("Fuzzy matching")
struct FuzzyMatchTests {
    @Test("Matches characters in order, case-insensitively")
    func matches() {
        #expect(FuzzyMatch.score("fjs", "Format JSON") != nil)
        #expect(FuzzyMatch.score("json", "Format JSON") != nil)
        #expect(FuzzyMatch.score("", "anything") == 0)
        #expect(FuzzyMatch.score("xyz", "Format JSON") == nil)
        #expect(FuzzyMatch.score("nosj", "JSON") == nil, "order matters")
    }

    @Test("Better matches rank higher")
    func ranking() {
        let candidates = ["Remove Duplicate Lines", "Sort Lines (A → Z)", "Format JSON", "Minify JSON", "Base64 Decode"]
        func best(_ query: String) -> String? {
            candidates.compactMap { c in FuzzyMatch.score(query, c).map { (c, $0) } }.max { $0.1 < $1.1 }?.0
        }
        #expect(best("format") == "Format JSON")
        #expect(best("dup") == "Remove Duplicate Lines")
        #expect(best("b64") == "Base64 Decode")
        #expect(best("sort") == "Sort Lines (A → Z)")
        #expect(best("mj") == "Minify JSON", "word starts count")
    }
}
