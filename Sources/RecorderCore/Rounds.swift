import Foundation

/// One phase mark taken from a `phase` event.
public struct PhaseMark: Equatable, Sendable {
    public var at: Int64
    public var phase: Phase
    public init(at: Int64, phase: Phase) {
        self.at = at
        self.phase = phase
    }
}

/// Pure functions that name rounds and assign events to rounds.
public enum Rounds {
    /// Round name for the 1-based ordinal of a draft/combat event.
    public static func name(ordinal n: Int) -> String {
        if n <= 4 { return "1-\(n)" }
        return "\((n - 5) / 7 + 2)-\((n - 5) % 7 + 1)"
    }

    /// Names for a sequence of draft/combat kinds.
    /// Returns nil if a draft is not in a draft slot, or a draft slot has no draft.
    /// Draft slots are ordinal 1 and every `x-4` with x >= 2.
    public static func names(for kinds: [Phase]) -> [String]? {
        var result: [String] = []
        for (index, kind) in kinds.enumerated() {
            let n = index + 1
            let name = Rounds.name(ordinal: n)
            let draftSlot = n == 1 || (n >= 5 && name.hasSuffix("-4"))
            switch kind {
            case .planning: return nil
            case .draft: if !draftSlot { return nil }
            case .combat: if draftSlot { return nil }
            }
            result.append(name)
        }
        return result
    }
}

/// Rounds of one match, built from its phase marks.
///
/// A mark is the END of its phase. A `draft` or `combat` mark ends one round.
/// A `planning` mark ends the preparation of a combat round.
/// If the last mark is `planning`, the combat of the next ordinal is running: it is a round too.
public struct RoundTimeline: Sendable {
    /// Largest normal gap between neighbouring marks. A longer gap breaks the naming.
    public static let maxMarkGapMs: Int64 = 60_000
    /// Snapshots are saved within this time of the `planning` mark.
    public static let snapshotWindowMs: Int64 = 2000

    public struct Round: Equatable, Sendable {
        public let ordinal: Int
        public let kind: Phase
        /// Time of the mark that ends the round. nil for the round that is still running.
        public let endAt: Int64?
        /// Time of the `planning` mark of a combat round.
        public let planningAt: Int64?
        /// nil if the whole match breaks the naming rule.
        public let name: String?
    }

    public let rounds: [Round]
    public let namesValid: Bool
    public let planningMarks: [Int64]
    private let hasMarks: Bool
    /// Number of rounds that have an end mark.
    private let closedRounds: Int

    /// `marks` must be sorted by time.
    public init(marks: [PhaseMark]) {
        hasMarks = !marks.isEmpty
        var kinds: [Phase] = []
        var ends: [Int64?] = []
        var plannings: [Int64?] = []
        var pending: Int64?
        var gapsOK = true
        for (i, mark) in marks.enumerated() {
            if i > 0, mark.at - marks[i - 1].at > RoundTimeline.maxMarkGapMs { gapsOK = false }
            if mark.phase == .planning {
                // Two planning marks in a row: the combat mark between them is lost.
                if pending != nil { gapsOK = false }
                pending = mark.at
            } else {
                kinds.append(mark.phase)
                ends.append(mark.at)
                plannings.append(mark.phase == .combat ? pending : nil)
                pending = nil
            }
        }
        closedRounds = kinds.count
        if let last = marks.last, last.phase == .planning {
            kinds.append(.combat)
            ends.append(nil)
            plannings.append(pending)
        }
        planningMarks = marks.filter { $0.phase == .planning }.map(\.at)
        let names = gapsOK ? Rounds.names(for: kinds) : nil
        namesValid = names != nil
        rounds = kinds.indices.map { i in
            Round(ordinal: i + 1, kind: kinds[i], endAt: ends[i], planningAt: plannings[i], name: names?[i])
        }
    }

    /// Display label for an ordinal: the name, or `?` with the ordinal.
    public func label(ordinal: Int) -> String {
        if let round = rounds.first(where: { $0.ordinal == ordinal }), let name = round.name {
            return name
        }
        if namesValid { return Rounds.name(ordinal: ordinal) }
        return "?(\(ordinal))"
    }

    /// Ordinal of the round an event at `at` belongs to: the first draft/combat mark at or after
    /// the event. Without such a mark it is the next ordinal. nil if there are no phase marks.
    public func ordinal(forEventAt at: Int64) -> Int? {
        if !hasMarks { return nil }
        for round in rounds {
            if let end = round.endAt, end >= at { return round.ordinal }
        }
        return closedRounds + 1
    }
}
