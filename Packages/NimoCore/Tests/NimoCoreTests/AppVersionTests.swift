import Foundation
import Testing
@testable import NimoCore

@Suite("Versions and release notes")
struct AppVersionTests {
    @Test("Versions compare part by part, not as text")
    func compare() throws {
        let v = { (s: String) in try #require(AppVersion(s)) }
        #expect(try v("0.10.0") > v("0.9.9"))
        #expect(try v("1.2") == v("1.2.0"))
        #expect(try v("v1.0.1") > v("1.0"))
        #expect(try v("2.0.0") > v("1.99.99"))
        #expect(try v("1.0.0.1") > v("1.0.0"))
        #expect(AppVersion("") == nil && AppVersion("beta") == nil && AppVersion("1..2") == nil && AppVersion("1.-2") == nil)
        #expect(try v("1.2").description == "1.2.0")
    }

    private let changelog = """
    # Changelog

    ## 0.3.0 — 2027-01-10
    - Code folding

    ## 0.2.0 — 2026-12-20
    - Split view
    - Faster search

    ## Unreleased ideas
    - not a version

    ## 0.1.0 — 2026-12-12
    - First build
    """

    @Test("Each version's notes are read from the changelog")
    func entries() {
        let entries = Changelog.entries(in: changelog)
        #expect(entries.map(\.version) == ["0.3.0", "0.2.0", "0.1.0"])
        #expect(entries[1].date == "2026-12-20")
        #expect(entries[1].notes == "- Split view\n- Faster search")
        #expect(!entries.contains { $0.notes.contains("not a version") }, "non-version sections are skipped")
    }

    @Test("After an update, the notes since the old version are shown")
    func since() {
        #expect(Changelog.entries(in: changelog, after: "0.1.0", upTo: "0.3.0").map(\.version) == ["0.3.0", "0.2.0"])
        #expect(Changelog.entries(in: changelog, after: "0.2.0", upTo: "0.2.0").isEmpty)
    }
}
