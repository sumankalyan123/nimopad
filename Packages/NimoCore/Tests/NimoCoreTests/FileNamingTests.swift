import Foundation
import Testing
@testable import NimoCore

@Suite("Sidebar file names")
struct FileNamingTests {
    @Test("Bad names are explained, good ones pass")
    func problems() {
        #expect(FileNaming.problem(with: "") != nil)
        #expect(FileNaming.problem(with: "   ") != nil)
        #expect(FileNaming.problem(with: "..") != nil)
        #expect(FileNaming.problem(with: "a/b.txt") != nil)
        #expect(FileNaming.problem(with: "a:b") != nil)
        #expect(FileNaming.problem(with: String(repeating: "x", count: 300)) != nil)
        #expect(FileNaming.problem(with: "notes.md") == nil)
        #expect(FileNaming.problem(with: ".gitignore") == nil)
    }

    @Test("Taken names get the next free number, like Finder")
    func unique() {
        #expect(FileNaming.uniqueName("untitled.txt", existing: []) == "untitled.txt")
        #expect(FileNaming.uniqueName("untitled.txt", existing: ["untitled.txt"]) == "untitled 2.txt")
        #expect(FileNaming.uniqueName("untitled.txt", existing: ["Untitled.TXT", "untitled 2.txt"]) == "untitled 3.txt")
        #expect(FileNaming.uniqueName("New Folder", existing: ["New Folder"]) == "New Folder 2")
        #expect(FileNaming.uniqueName("notes 2.md", existing: ["notes 2.md"]) == "notes 3.md", "keeps counting")
        #expect(FileNaming.uniqueName(".env", existing: [".env"]) == ".env 2")
    }

    @Test("Rename selects the name without its extension")
    func editableRange() {
        #expect(FileNaming.editableRange(of: "report.final.sql", isDirectory: false) == NSRange(location: 0, length: 12))
        #expect(FileNaming.editableRange(of: ".gitignore", isDirectory: false) == NSRange(location: 0, length: 10))
        #expect(FileNaming.editableRange(of: "Makefile", isDirectory: false) == NSRange(location: 0, length: 8))
        #expect(FileNaming.editableRange(of: "v1.2", isDirectory: true) == NSRange(location: 0, length: 4))
    }

    @Test("Fuzzy match reports which characters matched")
    func matchedOffsets() {
        #expect(FuzzyMatch.matchedOffsets("hlp", "helpers.js") == [0, 2, 3])
        #expect(FuzzyMatch.matchedOffsets("HJ", "helpers.js") == [0, 8])
        #expect(FuzzyMatch.matchedOffsets("zz", "helpers.js") == nil)
        #expect(FuzzyMatch.matchedOffsets("é", "café.md") == [3])
    }
}
