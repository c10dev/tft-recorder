import Foundation

/// Rules for the augment names that the reader gives. Cards that appear or fade out are read badly.
/// Only the readings of fading screenshots change: a clear reading is never joined to another name.
/// Pure functions.
public enum AugmentNames {
    /// Two card pictures with at least this correlation show the same card.
    public static let sameCardScore = 0.82
    /// A fading screenshot and the clear screenshot that fixes or drops it must be at most this far apart.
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

    /// True if `a` is `b` with a tier mark added: "대포" -> "대포 II", "꾸러미+" -> "꾸러미++". Tiers share
    /// the picture, and fading does not add a clean mark, so `a` can be another card.
    public static func addsTier(_ a: String, to b: String) -> Bool {
        let x = key(a), y = key(b)
        return x.count > y.count && x.hasPrefix(y) && x.dropFirst(y.count).allSatisfy { "IVX+".contains($0) }
    }

    public struct Seen: Equatable, Sendable {
        public var frame: Int
        public var at: Int64
        public var name: String
        public var confidence: Float
        public var fading: Bool
        public init(frame: Int, at: Int64, name: String, confidence: Float, fading: Bool) {
            self.frame = frame
            self.at = at
            self.name = name
            self.confidence = confidence
            self.fading = fading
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

    /// Settles the readings of one slot. `seen` is in time order. `clearFrames` are all clear offer
    /// screenshots (any slot) in time order. Only fading readings change:
    /// 1. A clear offer screenshot follows within `maxGapMs`: the card is appearing. Drop the reading.
    /// 2. Else, the nearest earlier clear reading of this slot within `maxGapMs` has the same card
    ///    picture: the card is fading out. Take its name and set `corrected`, except when the reading
    ///    adds a tier mark to that name.
    /// 3. Else keep the name.
    /// One spelling per key. Clear readings vote first. Fading readings vote only for a key without clear ones.
    /// `sameCard` takes two frame numbers, the fading one first.
    public static func settle(
        _ seen: [Seen], clearFrames: [(frame: Int, at: Int64)], sameCard: (Int, Int) -> Bool
    ) -> [Fixed] {
        struct Reading {
            var seen: Seen
            var name: String
        }
        var readings: [Reading] = []
        for s in seen {
            guard let name = clean(s.name), !key(name).isEmpty else { continue }
            readings.append(Reading(seen: s, name: name))
        }

        // One spelling per key: most seen, then highest confidence, then first seen.
        var spellings: [String: String] = [:]
        for fading in [false, true] {
            var stats: [String: [String: (count: Int, confidence: Float, first: Int)]] = [:]
            for (i, r) in readings.enumerated() where r.seen.fading == fading {
                let k = key(r.name)
                if fading, spellings[k] != nil { continue }
                var entry = stats[k, default: [:]][r.name] ?? (0, 0, i)
                entry.count += 1
                entry.confidence = max(entry.confidence, r.seen.confidence)
                stats[k, default: [:]][r.name] = entry
            }
            for (k, byName) in stats {
                let ranked = byName.sorted {
                    if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
                    if $0.value.confidence != $1.value.confidence { return $0.value.confidence > $1.value.confidence }
                    return $0.value.first < $1.value.first
                }
                spellings[k] = ranked[0].key
            }
        }

        var out: [Fixed] = []
        for (i, r) in readings.enumerated() {
            let own = spellings[key(r.name)] ?? r.name
            guard r.seen.fading else {
                out.append(Fixed(frame: r.seen.frame, name: own, corrected: false))
                continue
            }
            if clearFrames.contains(where: { $0.at > r.seen.at && $0.at - r.seen.at <= maxGapMs }) { continue }
            let earlier = readings[..<i].last { !$0.seen.fading && r.seen.at - $0.seen.at <= maxGapMs && $0.seen.at <= r.seen.at }
            if let earlier, !addsTier(r.name, to: earlier.name), sameCard(r.seen.frame, earlier.seen.frame) {
                out.append(Fixed(frame: r.seen.frame, name: spellings[key(earlier.name)] ?? earlier.name, corrected: true))
            } else {
                out.append(Fixed(frame: r.seen.frame, name: own, corrected: false))
            }
        }
        return out
    }
}
