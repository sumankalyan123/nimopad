import Foundation

/// Reading log lines: their level (for colours) and their time (for Jump to Time).
public enum LogLine {
    public enum Level: Int, Sendable, Comparable {
        case trace, debug, info, warning, error
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// Where the level word is and which level it names, looking at the start of the line
    /// ("ERROR", "[warn]", "level=error", "E/", …). Nil when there's none.
    public static func level(in line: String) -> (level: Level, range: NSRange)? {
        let string = line as NSString
        let head = NSRange(location: 0, length: min(string.length, 240))
        guard let match = levelPattern.firstMatch(in: line, range: head) else { return nil }
        let range = match.range(at: 1)
        let word = string.substring(with: range).lowercased()
        let level: Level
        switch word {
        case "fatal", "crit", "critical", "error", "err", "severe", "panic", "alert", "emerg", "emergency": level = .error
        case "warn", "warning": level = .warning
        case "info", "notice": level = .info
        case "debug", "dbg", "fine": level = .debug
        default: level = .trace
        }
        return (level, range)
    }

    private static let levelPattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}_])(fatal|crit(?:ical)?|error|err|severe|panic|alert|emerg(?:ency)?|warn(?:ing)?|info|notice|debug|dbg|trace|fine)(?![\p{L}\p{N}_])"#,
        options: [.caseInsensitive])

    // MARK: Time

    /// The time a line starts with, in the common log formats:
    /// `2026-12-14T10:11:12.345Z`, `2026-12-14 10:11:12,345`, `[14/Dec/2026:10:11:12 +0000]`
    /// (web servers), `Dec 14 10:11:12` (syslog; this year), and Unix seconds or milliseconds.
    /// Times without a zone are local time.
    public static func date(in line: String, calendar: Calendar = .current, now: Date = Date()) -> Date? {
        let string = line as NSString
        let head = NSRange(location: 0, length: min(string.length, 80))
        if let m = isoPattern.firstMatch(in: line, range: head) {
            func int(_ i: Int) -> Int? { m.range(at: i).location == NSNotFound ? nil : Int(string.substring(with: m.range(at: i))) }
            var parts = DateComponents(year: int(1), month: int(2), day: int(3), hour: int(4), minute: int(5), second: int(6))
            if m.range(at: 7).location != NSNotFound {
                let fraction = string.substring(with: m.range(at: 7))
                parts.nanosecond = Int((Double("0." + fraction) ?? 0) * 1_000_000_000)
            }
            var zoned = calendar
            if m.range(at: 8).location != NSNotFound, let zone = timeZone(string.substring(with: m.range(at: 8))) { zoned.timeZone = zone }
            return zoned.date(from: parts)
        }
        if let m = webPattern.firstMatch(in: line, range: head) {
            func text(_ i: Int) -> String { string.substring(with: m.range(at: i)) }
            guard let month = months[text(2).lowercased()] else { return nil }
            var zoned = calendar
            if let zone = timeZone(text(7)) { zoned.timeZone = zone }
            return zoned.date(from: DateComponents(year: Int(text(3)), month: month, day: Int(text(1)),
                                                   hour: Int(text(4)), minute: Int(text(5)), second: Int(text(6))))
        }
        if let m = syslogPattern.firstMatch(in: line, range: head) {
            func text(_ i: Int) -> String { string.substring(with: m.range(at: i)) }
            guard let month = months[text(1).lowercased()] else { return nil }
            var parts = DateComponents(year: calendar.component(.year, from: now), month: month, day: Int(text(2)),
                                       hour: Int(text(3)), minute: Int(text(4)), second: Int(text(5)))
            // A December line read in January is from last year.
            if let date = calendar.date(from: parts), date > now.addingTimeInterval(86_400) { parts.year! -= 1 }
            return calendar.date(from: parts)
        }
        if let m = epochPattern.firstMatch(in: line, range: head), let value = Double(string.substring(with: m.range(at: 1))) {
            let seconds = value > 100_000_000_000 ? value / 1000 : value
            guard seconds > 946_684_800, seconds < 4_102_444_800 else { return nil }   // 2000…2100
            return Date(timeIntervalSince1970: seconds)
        }
        return nil
    }

    private static let isoPattern = try! NSRegularExpression(pattern:
        #"^\W{0,3}(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:[.,](\d{1,9}))?\s?(Z|[+-]\d{2}:?\d{2})?"#)
    private static let webPattern = try! NSRegularExpression(pattern:
        #"\[(\d{1,2})/([A-Za-z]{3})/(\d{4}):(\d{2}):(\d{2}):(\d{2})\s*([+-]\d{4})?\]"#)
    private static let syslogPattern = try! NSRegularExpression(pattern:
        #"^\W{0,3}([A-Za-z]{3})\s+(\d{1,2})\s+(\d{2}):(\d{2}):(\d{2})"#)
    private static let epochPattern = try! NSRegularExpression(pattern: #"^\W{0,3}(\d{10}(?:\d{3})?(?:\.\d+)?)\b"#)
    private static let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                                 "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]

    private static func timeZone(_ text: String) -> TimeZone? {
        if text == "Z" { return TimeZone(secondsFromGMT: 0) }
        let digits = text.filter(\.isNumber)
        guard digits.count == 4, let value = Int(digits) else { return nil }
        let seconds = (value / 100 * 3600 + value % 100 * 60) * (text.hasPrefix("-") ? -1 : 1)
        return TimeZone(secondsFromGMT: seconds)
    }

    /// The first line at or after `target` in a log whose lines are in time order, found by
    /// bisection (lines without a time borrow the next one's). `line(i)` reads line i.
    public static func firstLine(atOrAfter target: Date, lineCount: Int, calendar: Calendar = .current, now: Date = Date(),
                                 line: (Int) -> String) -> Int? {
        guard lineCount > 0 else { return nil }
        func time(near index: Int) -> Date? {
            var i = index
            while i < min(lineCount, index + 50) {
                if let date = date(in: line(i), calendar: calendar, now: now) { return date }
                i += 1
            }
            return nil
        }
        var low = 0, high = lineCount          // the answer is in [low, high]
        while low < high {
            let mid = (low + high) / 2
            if let date = time(near: mid), date < target { low = mid + 1 } else { high = mid }
        }
        return low < lineCount ? low : lineCount - 1
    }
}

/// Which lines of a file the viewer shows: only the matching ones, or all but them.
/// Rows are what's on screen; lines are the file's (both 0-based).
public struct LineFilter: Sendable, Equatable {
    /// The lines that matched, ascending.
    public var matches: [Int]
    /// True: hide the matching lines and show the rest.
    public var hides: Bool

    public init(matches: [Int], hides: Bool) {
        self.matches = matches
        self.hides = hides
    }

    public func rowCount(lineCount: Int) -> Int {
        hides ? max(0, lineCount - matches.count) : matches.count
    }

    /// The file line shown in `row`, or nil past the end.
    public func line(forRow row: Int, lineCount: Int) -> Int? {
        guard row >= 0, row < rowCount(lineCount: lineCount) else { return nil }
        guard hides else { return matches[row] }
        // The row-th line that isn't a match: the smallest line L with L - (matches ≤ L) == row.
        var low = row, high = row + matches.count
        while low < high {
            let mid = (low + high) / 2
            if mid - matchesUpTo(mid) + 1 > row { high = mid } else { low = mid + 1 }
        }
        return low
    }

    /// The row showing `line`, or the next row after it when that line is filtered out.
    public func row(forLine line: Int) -> Int {
        let upTo = matchesUpTo(line)            // matches ≤ line
        if hides { return line - upTo + (isMatch(line) ? 1 : 0) }
        return isMatch(line) ? upTo - 1 : upTo
    }

    public func isMatch(_ line: Int) -> Bool {
        let index = firstIndex(atLeast: line)
        return index < matches.count && matches[index] == line
    }

    private func matchesUpTo(_ line: Int) -> Int { firstIndex(atLeast: line + 1) }

    private func firstIndex(atLeast value: Int) -> Int {
        var low = 0, high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
