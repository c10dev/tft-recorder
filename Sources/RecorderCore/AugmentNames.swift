import Foundation

/// Rules for the augment names that the reader gives. Cards that appear or fade out are read badly
/// for a few screenshots. These rules join such readings to the card that stays, and only when
/// everything agrees: a wrong name is worse than a missing one. Pure functions.
public enum AugmentNames {
    /// Two card pictures with at least this correlation show the same card.
    public static let sameCardScore = 0.82
    /// A misread screenshot and the screenshot of its neighbor must be at most this far apart.
    public static let maxGapMs: Int64 = 1000

    private static let leadingMarks: Set<Character> = [".", ",", "·", "•", "-", "'", "\"", "`"]
    private static let numeralCharacters: Set<Character> = ["I", "V", "X", "l", "|", "1"]
    private static let letterNumerals: Set<Character> = ["I", "V", "X", "l", "|"]

    private static func isHangul(_ c: Character) -> Bool {
        c.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) || (0x1100...0x11FF).contains($0.value) }
    }

    /// Removes spaces and marks at the start, and spaces at the end. A roman numeral at the end that
    /// follows a Hangul letter or a space is written with `I` for `l`, `|` and `1`: "대포 |I" -> "대포 II".
    /// Nil if nothing is left.
    public static func clean(_ raw: String) -> String? {
        var chars = Array(raw)
        while let first = chars.first, first.isWhitespace || leadingMarks.contains(first) { chars.removeFirst() }
        while let last = chars.last, last.isWhitespace { chars.removeLast() }
        guard !chars.isEmpty else { return nil }
        var start = chars.count
        while start > 0, numeralCharacters.contains(chars[start - 1]) { start -= 1 }
        if start > 0, start < chars.count, isHangul(chars[start - 1]) || chars[start - 1].isWhitespace,
           chars[start...].contains(where: { letterNumerals.contains($0) })
        {
            for i in start..<chars.count where ["l", "|", "1"].contains(chars[i]) { chars[i] = "I" }
        }
        return String(chars)
    }

    /// For comparison: the name without spaces. Marks stay: they tell real augments apart.
    public static func key(_ name: String) -> String {
        String(name.filter { !$0.isWhitespace })
    }

    /// True if `a` is a misread of `b`: other key, the same characters that are not Hangul (digits,
    /// numerals, "+", marks) in the same order, the same length, and an edit distance of at most 2
    /// and at most half of the length.
    public static func looksMisread(_ a: String, as b: String) -> Bool {
        let x = key(a), y = key(b)
        guard x != y, x.count == y.count, x.filter({ !isHangul($0) }) == y.filter({ !isHangul($0) }) else { return false }
        let distance = HUDText.editDistance(x, y)
        return distance <= 2 && Double(distance) <= Double(x.count) / 2
    }

    public struct Seen: Equatable, Sendable {
        public var frame: Int
        public var name: String
        public var confidence: Float
        public init(frame: Int, name: String, confidence: Float) {
            self.frame = frame
            self.name = name
            self.confidence = confidence
        }
    }

    public struct Fixed: Equatable, Sendable {
        public var frame: Int
        public var name: String
        public var corrected: Bool
        public init(frame: Int, name: String, corrected: Bool) {
            self.frame = frame
            self.name = name
            self.corrected = corrected
        }
    }

    private struct Item {
        var frame: Int
        var key: String
        var confidence: Float
    }

    private struct Group {
        var key: String
        var items: [Item]
        var spelling = ""
        var count: Int { items.count }
        var best: Float { items.map(\.confidence).max() ?? 0 }
    }

    /// Fixes the readings of one slot. `seen` is in time order. `firstOffer` and `lastOffer` are the
    /// first and last screenshot of the preparation that show the cards (any slot). A reading takes
    /// the name of its neighbor only when it is the only reading of its name, at the first or last
    /// offer screenshot, with low confidence, and the neighbor has more readings and higher confidence,
    /// the names look alike, the screenshots are close in time and the card pictures match.
    /// `closeInTime` and `sameCard` take two frame numbers, the possible misread first.
    public static func settle(
        _ seen: [Seen], firstOffer: Int, lastOffer: Int,
        closeInTime: (Int, Int) -> Bool, sameCard: (Int, Int) -> Bool
    ) -> [Fixed] {
        // Clean names, drop unread ones, join runs with the same key.
        var items: [Item] = []
        var names: [String] = []
        for s in seen {
            guard let name = clean(s.name), !key(name).isEmpty else { continue }
            items.append(Item(frame: s.frame, key: key(name), confidence: s.confidence))
            names.append(name)
        }
        var groups: [Group] = []
        for item in items {
            if groups.last?.key == item.key {
                groups[groups.count - 1].items.append(item)
            } else {
                groups.append(Group(key: item.key, items: [item]))
            }
        }

        // One spelling per key: most seen, then highest confidence, then first seen.
        var spellings: [String: String] = [:]
        var stats: [String: [String: (count: Int, confidence: Float, first: Int)]] = [:]
        for (i, item) in items.enumerated() {
            var entry = stats[item.key, default: [:]][names[i]] ?? (0, 0, i)
            entry.count += 1
            entry.confidence = max(entry.confidence, item.confidence)
            stats[item.key, default: [:]][names[i]] = entry
        }
        for (key, byName) in stats {
            let ranked = byName.sorted {
                if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
                if $0.value.confidence != $1.value.confidence { return $0.value.confidence > $1.value.confidence }
                return $0.value.first < $1.value.first
            }
            spellings[key] = ranked[0].key
        }
        for g in groups.indices { groups[g].spelling = spellings[groups[g].key] ?? "" }

        // A single low-confidence reading at an edge takes the name of the group next to it.
        var target: [Int: Int] = [:]
        for m in groups.indices where groups[m].count == 1 && groups[m].best <= 0.5 {
            let frame = groups[m].items[0].frame
            var neighbors: [Int] = []
            if frame == firstOffer, m + 1 < groups.count { neighbors.append(m + 1) }
            if frame == lastOffer, m >= 1 { neighbors.append(m - 1) }
            for n in neighbors {
                guard groups[n].count >= 2, groups[n].best > groups[m].best,
                      looksMisread(groups[m].spelling, as: groups[n].spelling)
                else { continue }
                let near = n < m ? groups[n].items[groups[n].count - 1].frame : groups[n].items[0].frame
                if closeInTime(frame, near), sameCard(frame, near) {
                    target[m] = n
                    break
                }
            }
        }

        var out: [Fixed] = []
        for (g, group) in groups.enumerated() {
            let fixed = target[g].map { groups[$0].spelling }
            let name = fixed ?? group.spelling
            for item in group.items {
                out.append(Fixed(frame: item.frame, name: name, corrected: fixed != nil))
            }
        }
        return out
    }
}
