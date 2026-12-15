import Testing
@testable import NimoCore

@Suite("Sidebar file filter")
struct FileQueryTests {
    let files = [
        "Nimopad/Editor/ImageViewer.swift", "NimopadTests/ImageViewerTests.swift", "Nimopad/Document/HistoryManager.swift",
        "NimopadTests/Release019Tests.swift", "NimopadTests/Release020Tests.swift", "NimopadTests/ReleaseTests.swift",
        "README.md", "docs/design/README.md", "docs/roadmap.md", "tools/release.sh", "website/icon.png",
        "Nimopad/Views/WelcomeView.swift", "Nimopad/Workspace/TabBarView.swift",
    ]

    /// The files `query` finds, best first.
    func find(_ query: String) -> [String] {
        let q = FileQuery(query)
        return files.compactMap { f in q.match(path: f).map { (f, $0.score) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.count < $1.0.count }.map(\.0)
    }

    @Test("A plain word: side-by-side matches first, scattered letters after")
    func plainWord() {
        let found = find("image")
        #expect(Array(found.prefix(2)) == ["Nimopad/Editor/ImageViewer.swift", "NimopadTests/ImageViewerTests.swift"])
        #expect(found.contains("Nimopad/Document/HistoryManager.swift"), "fuzzy still works, ranked lower")
        #expect(find("hmgr") == ["Nimopad/Document/HistoryManager.swift"], "abbreviations")
    }

    @Test("Several words narrow together, in any order; a folder counts")
    func severalWords() {
        #expect(find("tests image") == ["NimopadTests/ImageViewerTests.swift"])
        #expect(find("image tests") == ["NimopadTests/ImageViewerTests.swift"])
        #expect(find("docs readme") == ["docs/design/README.md"])
    }

    @Test("Wildcards, file types and anchors")
    func patterns() {
        #expect(Set(find("*.md")) == ["README.md", "docs/design/README.md", "docs/roadmap.md"])
        #expect(Set(find(".md")) == ["README.md", "docs/design/README.md", "docs/roadmap.md"])
        #expect(find(".sh") == ["tools/release.sh"])
        #expect(Set(find("Release0??Tests*")) == ["NimopadTests/Release019Tests.swift", "NimopadTests/Release020Tests.swift"])
        #expect(find("docs/*.md") == ["docs/roadmap.md", "docs/design/README.md"])
        #expect(Set(find("^image")) == ["Nimopad/Editor/ImageViewer.swift", "NimopadTests/ImageViewerTests.swift"])
        #expect(find("viewer.swift$") == ["Nimopad/Editor/ImageViewer.swift"])
        #expect(find("^readme.md$") == ["README.md", "docs/design/README.md"])
    }

    @Test("Regular expressions, on the name or the path")
    func regex() {
        #expect(Set(find("/release\\d+tests/")) == ["NimopadTests/Release019Tests.swift", "NimopadTests/Release020Tests.swift"])
        #expect(Set(find("/Release\\d+")) == ["NimopadTests/Release019Tests.swift", "NimopadTests/Release020Tests.swift"], "no closing / needed")
        #expect(find("/^docs/.*map/") == ["docs/roadmap.md"], "a / inside: the path")
        #expect(Set(find("/(tab|welcome)/ view")) == ["Nimopad/Views/WelcomeView.swift", "Nimopad/Workspace/TabBarView.swift"])
        let broken = FileQuery("/[a-")
        #expect(broken.invalidPattern == "[a-")
        #expect(broken.match(path: "anything") == nil)
    }

    @Test("Leaving files out")
    func exclusions() {
        #expect(find("release !test") == ["tools/release.sh"])
        #expect(find(".md !docs/") == ["README.md"])
        #expect(Set(find("*.swift !*tests.swift")) == ["Nimopad/Editor/ImageViewer.swift", "Nimopad/Document/HistoryManager.swift",
                                                       "Nimopad/Views/WelcomeView.swift", "Nimopad/Workspace/TabBarView.swift"])
        #expect(find("view !image !/^tab/") == ["Nimopad/Views/WelcomeView.swift"])
        #expect(find("!\"release\" .swift").allSatisfy { !$0.lowercased().contains("release") })
    }

    @Test("Quoted text is matched exactly, spaces and all")
    func quoted() {
        #expect(FileQuery.tokens("\"tab bar\" !\"view model\" x").map(\.text) == ["tab bar", "!view model", "x"])
        #expect(find("\"barview\"") == ["Nimopad/Workspace/TabBarView.swift"])
        #expect(find("\"brv\"").isEmpty, "not fuzzy")
    }

    @Test("Highlights mark the matched letters of the name")
    func highlights() {
        #expect(FileQuery("hlp").match(path: "src/helpers.js")?.highlights == [0, 2, 3])
        #expect(FileQuery("view").match(path: "a/ImageViewer.swift")?.highlights == [5, 6, 7, 8])
        #expect(FileQuery(".md").match(path: "README.md")?.highlights == [6, 7, 8])
        #expect(FileQuery("/\\d+/").match(path: "Release019Tests.swift")?.highlights == [7, 8, 9])
    }

    @Test("Case doesn't matter, and an empty query matches everything")
    func basics() {
        #expect(find("IMAGEVIEWER").count == 2)
        #expect(FileQuery("   ").isEmpty)
        #expect(FileQuery("").match(path: "x") == FileQuery.Match(score: 0, highlights: []))
    }
}
