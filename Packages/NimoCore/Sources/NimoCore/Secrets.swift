import Foundation

/// Spots text that looks like a password, an access key or a private key, so Nimopad can
/// offer to keep a tab private (its text never written to disk) and keep it out of history.
public enum SecretScanner {
    public enum Finding: String, Sendable, CaseIterable {
        case privateKey, accessToken, password
    }

    /// Only the start of very long texts is looked at (enough for config files and notes).
    public static let scanLength = 1_000_000

    private static let patterns: [(Finding, NSRegularExpression)] = {
        func re(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: options)
        }
        return [
            (.privateKey, re(#"-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----"#)),
            (.accessToken, re(#"\bAKIA[0-9A-Z]{16}\b"#)),                                   // AWS
            (.accessToken, re(#"\b(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,})"#)),   // GitHub
            (.accessToken, re(#"\bxox[abprs]-[A-Za-z0-9-]{10,}"#)),                         // Slack
            (.accessToken, re(#"\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{20,}"#)),                 // OpenAI, Anthropic
            (.accessToken, re(#"\bAIza[0-9A-Za-z_-]{35}\b"#)),                              // Google
            (.accessToken, re(#"\b[sr]k_live_[0-9A-Za-z]{20,}"#)),                          // Stripe
            (.accessToken, re(#"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#)),  // JWT
            (.password, re(#"(?:password|passwd|pwd|secret|api[_-]?key|access[_-]?token|client[_-]?secret)["']?\s*[:=]\s*["']?[^\s"']{6,}"#,
                           [.caseInsensitive])),
        ]
    }()

    /// What kinds of secrets the text seems to hold (empty: none found).
    public static func findings(in text: String) -> Set<Finding> {
        let string = text as NSString
        let range = NSRange(location: 0, length: min(string.length, scanLength))
        var found: Set<Finding> = []
        for (finding, expression) in patterns where !found.contains(finding) {
            if expression.firstMatch(in: text, range: range) != nil { found.insert(finding) }
        }
        return found
    }

    public static func containsSecrets(_ text: String) -> Bool { !findings(in: text).isEmpty }
}
