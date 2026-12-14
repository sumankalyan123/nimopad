import Foundation
import Testing
@testable import NimoCore

@Suite("Version history, secrets, taking a change back")
struct HistoryTests {
    private func store() -> HistoryStore {
        HistoryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("nimo-history-\(UUID().uuidString)"))
    }

    @Test("Versions are kept, identical text is stored once, and text comes back")
    func recordAndRead() throws {
        let history = store()
        let key = HistoryStore.key(forFileAt: URL(fileURLWithPath: "/tmp/a.txt"))
        let now = Date()
        try history.record("one", key: key, title: "a.txt", kind: .opened, date: now.addingTimeInterval(-30))
        #expect(try history.record("one", key: key, title: "a.txt", kind: .saved, date: now.addingTimeInterval(-20)) == nil)
        try history.record("two\r\nlines ü", key: key, title: "a.txt", kind: .saved, date: now)
        let versions = history.versions(key: key)
        #expect(versions.map(\.kind) == [.opened, .saved])
        #expect(history.text(of: versions[1], key: key) == "two\r\nlines ü")
        #expect(history.items().map(\.title) == ["a.txt"])
        history.removeAll(key: key)
        #expect(history.versions(key: key).isEmpty)
    }

    @Test("Old versions are thinned like Time Machine")
    func thinning() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        func version(_ ago: TimeInterval) -> HistoryVersion {
            HistoryVersion(id: "\(ago)", date: now.addingTimeInterval(-ago), kind: .snapshot, length: 1, hash: "\(ago)")
        }
        // Every minute for 3 hours, then hourly for 40 days, then one 200 days old.
        let versions = (0..<180).map { version(Double($0) * 60) } + (3..<960).map { version(Double($0) * 3600) } + [version(200 * 86_400)]
        let kept = HistoryStore.thinned(versions, now: now)
        #expect(kept.count <= HistoryStore.maxVersionsPerItem)
        #expect(kept.filter { now.timeIntervalSince($0.date) < 3600 }.count == 60, "every version of the last hour")
        #expect(!kept.contains { now.timeIntervalSince($0.date) > 90 * 86_400 }, "nothing older than 90 days")
        #expect(kept.last?.date == now, "the newest stays")
        let daily = kept.filter { (86_400 + 1)..<(29 * 86_400) ~= now.timeIntervalSince($0.date) }
        #expect(Set(daily.map { Int($0.date.timeIntervalSince1970 / 86_400) }).count == daily.count, "one a day")
        #expect(daily.count >= 27)
    }

    @Test("The history stays under its size limit, oldest versions first")
    func trimming() throws {
        let history = HistoryStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("nimo-history-\(UUID().uuidString)"),
                                   maxTotalBytes: 3000)
        var generator = SystemRandomNumberGenerator()
        for n in 0..<6 {   // random text barely compresses: about 1 KB each
            let text = (0..<1000).map { _ in String(UnicodeScalar(UInt8.random(in: 65...90, using: &generator))) }.joined()
            try history.record(text, key: "tab:\(n % 2)", title: "t", kind: .snapshot, date: Date().addingTimeInterval(Double(n)))
        }
        history.trimToSize()
        let left = history.versions(key: "tab:0") + history.versions(key: "tab:1")
        #expect(left.count <= 3 && !left.isEmpty)
        #expect(left.allSatisfy { $0.date >= Date().addingTimeInterval(1) }, "the oldest went first")
    }

    @Test("Files that usually hold secrets are recognised by name")
    func sensitiveNames() {
        for name in [".env", ".env.local", "prod.env", "id_rsa", "id_ed25519.pub", "server.pem", "cert.key", ".netrc", "vault.kdbx"] {
            #expect(HistoryStore.isSensitiveFileName(name), "\(name)")
        }
        for name in ["notes.txt", "environment.md", "keys.swift", "README"] {
            #expect(!HistoryStore.isSensitiveFileName(name), "\(name)")
        }
    }

    @Test("Passwords, tokens and private keys are spotted; ordinary text isn't")
    func secrets() {
        #expect(SecretScanner.findings(in: "-----BEGIN OPENSSH PRIVATE KEY-----\nabc") == [.privateKey])
        #expect(SecretScanner.findings(in: "aws: AKIAABCDEFGHIJKLMNOP") == [.accessToken])
        #expect(SecretScanner.findings(in: "token ghp_" + String(repeating: "a", count: 36)) == [.accessToken])
        #expect(SecretScanner.findings(in: "key = sk-ant-" + String(repeating: "b", count: 30)) == [.accessToken])
        #expect(SecretScanner.findings(in: "DB_PASSWORD=hunter2hunter") == [.password])
        #expect(SecretScanner.findings(in: "\"api_key\": \"abcdef123456\"") == [.password])
        #expect(SecretScanner.findings(in: "Remember the password for the wifi.\nfunc password() {}").isEmpty)
        #expect(SecretScanner.findings(in: "").isEmpty)
    }

    @Test("Compare can take one change back from the left, keeping the line endings")
    func takeChangeBack() throws {
        func apply(_ left: String, _ right: String, hunk: Int = 0) throws -> String {
            let result = LineDiff.compare(left, right)
            let change = try #require(result.replacement(forHunk: hunk, inRight: right))
            return (right as NSString).replacingCharacters(in: change.range, with: change.text)
        }
        #expect(try apply("a\nb\nc\n", "a\nB\nc\n") == "a\nb\nc\n")                 // changed
        #expect(try apply("a\nb\nc\n", "a\nc\n") == "a\nb\nc\n")                     // removed on the right
        #expect(try apply("a\nc\n", "a\nb\nc\n") == "a\nc\n")                        // added on the right
        #expect(try apply("a\r\nb\r\n", "a\r\nX\r\n") == "a\r\nb\r\n")               // CRLF kept
        #expect(try apply("a\nb", "a") == "a\nb")                                    // at the end, no final break
        #expect(try apply("a\nb\nc", "a\nB\nc") == "a\nb\nc")
        let two = LineDiff.compare("1\n2\n3\n4\n5\n6\n", "1\nX\n3\n4\n5\nY\n")
        let second = try #require(two.replacement(forHunk: 1, inRight: "1\nX\n3\n4\n5\nY\n"))
        #expect(("1\nX\n3\n4\n5\nY\n" as NSString).replacingCharacters(in: second.range, with: second.text) == "1\nX\n3\n4\n5\n6\n",
                "only the chosen change")
        #expect(two.replacement(forHunk: 0, inRight: "different\n") == nil, "the text changed since comparing")
    }
}
