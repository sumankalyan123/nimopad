import Foundation

/// Myers' O(ND) difference algorithm in linear space (divide and conquer on the "middle
/// snake"), over sequences of Ints, with a budget: it counts the steps it takes and gives
/// up when they pass `stepLimit` (or when `isCancelled` says so) instead of running for
/// minutes. Each step is one comparison of two lines, so the limit bounds the real work —
/// whatever the texts look like (unrelated, shuffled, reversed…).
struct MyersDiff {
    struct GaveUp: Error {}

    private let a: [Int]
    private let b: [Int]
    private let stepLimit: Int
    private let isCancelled: () -> Bool
    private var steps = 0
    /// Lines of `a` that were removed / lines of `b` that were inserted.
    private(set) var removed: [Bool]
    private(set) var inserted: [Bool]

    /// Compares `a` with `b`; throws `GaveUp` past the step limit or when cancelled.
    static func run(_ a: [Int], _ b: [Int], stepLimit: Int, isCancelled: @escaping () -> Bool = { false })
        throws -> (removed: [Bool], inserted: [Bool]) {
        var steps = 0
        return try run(a, b, stepLimit: stepLimit, stepsUsed: &steps, isCancelled: isCancelled)
    }

    /// The same, also telling how many steps it took (to share one budget between runs).
    static func run(_ a: [Int], _ b: [Int], stepLimit: Int, stepsUsed: inout Int,
                    isCancelled: @escaping () -> Bool = { false }) throws -> (removed: [Bool], inserted: [Bool]) {
        var diff = MyersDiff(a: a, b: b, stepLimit: stepLimit, isCancelled: isCancelled)
        defer { stepsUsed = diff.steps }
        try diff.compare(0, a.count, 0, b.count)
        return (diff.removed, diff.inserted)
    }

    private init(a: [Int], b: [Int], stepLimit: Int, isCancelled: @escaping () -> Bool) {
        self.a = a
        self.b = b
        self.stepLimit = stepLimit
        self.isCancelled = isCancelled
        removed = Array(repeating: false, count: a.count)
        inserted = Array(repeating: false, count: b.count)
    }

    private mutating func spend(_ count: Int) throws {
        steps += count
        if steps > stepLimit { throw GaveUp() }
        if steps & 0xFFFF < count && isCancelled() { throw GaveUp() }     // look now and then
    }

    /// Diffs a[aLo..<aHi] against b[bLo..<bHi].
    private mutating func compare(_ aLo: Int, _ aHi: Int, _ bLo: Int, _ bHi: Int) throws {
        var aLo = aLo, aHi = aHi, bLo = bLo, bHi = bHi
        // Common start and end aren't part of the problem.
        while aLo < aHi, bLo < bHi, a[aLo] == b[bLo] { aLo += 1; bLo += 1 }
        while aLo < aHi, bLo < bHi, a[aHi - 1] == b[bHi - 1] { aHi -= 1; bHi -= 1 }
        if aLo == aHi { for j in bLo..<bHi { inserted[j] = true }; return }
        if bLo == bHi { for i in aLo..<aHi { removed[i] = true }; return }

        let (start, finish) = try middleSnake(aLo, aHi, bLo, bHi)
        // Safety: a snake covering the whole box would recurse forever (can't happen once
        // the common ends are trimmed, but never risk it).
        if start == (aLo, bLo) && finish == (aHi, bHi) {
            for i in aLo..<aHi { removed[i] = true }
            for j in bLo..<bHi { inserted[j] = true }
            return
        }
        try compare(aLo, start.0, bLo, start.1)
        try compare(start.0, finish.0, start.1, finish.1)     // the snake itself: at most one edit
        try compare(finish.0, aHi, finish.1, bHi)
    }

    /// The middle snake of the box: Myers searching forwards from the top-left and backwards
    /// from the bottom-right until the two meet.
    private mutating func middleSnake(_ left: Int, _ right: Int, _ top: Int, _ bottom: Int) throws
        -> ((Int, Int), (Int, Int)) {
        let width = right - left, height = bottom - top
        let delta = width - height
        let maxD = (width + height + 1) / 2
        let offset = maxD + 1
        var forward = [Int](repeating: 0, count: 2 * maxD + 3)
        var backward = [Int](repeating: 0, count: 2 * maxD + 3)
        forward[1 + offset] = left
        backward[1 + offset] = bottom

        for d in 0...maxD {
            // Forwards.
            var k = d
            while k >= -d {
                let c = k - delta
                var x: Int, px: Int
                if k == -d || (k != d && forward[k - 1 + offset] < forward[k + 1 + offset]) {
                    x = forward[k + 1 + offset]; px = x
                } else {
                    px = forward[k - 1 + offset]; x = px + 1
                }
                var y = top + (x - left) - k
                let py = (d == 0 || x != px) ? y : y - 1
                let x0 = x
                while x < right, y < bottom, a[x] == b[y] { x += 1; y += 1 }
                try spend(1 + x - x0)
                forward[k + offset] = x
                if delta & 1 != 0, c >= -(d - 1), c <= d - 1, y >= backward[c + offset] {
                    return ((px, py), (x, y))
                }
                k -= 2
            }
            // Backwards.
            var c = d
            while c >= -d {
                let k = c + delta
                var y: Int, py: Int
                if c == -d || (c != d && backward[c - 1 + offset] > backward[c + 1 + offset]) {
                    y = backward[c + 1 + offset]; py = y
                } else {
                    py = backward[c - 1 + offset]; y = py - 1
                }
                var x = left + (y - top) + k
                let px = (d == 0 || y != py) ? x : x + 1
                let y0 = y
                while x > left, y > top, a[x - 1] == b[y - 1] { x -= 1; y -= 1 }
                try spend(1 + y0 - y)
                backward[c + offset] = y
                if delta & 1 == 0, k >= -d, k <= d, x <= forward[k + offset] {
                    return ((x, y), (px, py))
                }
                c -= 2
            }
        }
        // Unreachable for a box with both sides non-empty.
        return ((left, top), (right, bottom))
    }
}
