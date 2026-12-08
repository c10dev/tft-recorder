import Foundation
import XCTest
@testable import RecorderCore

final class RoundsTests: TempDirTestCase {
    func testRoundNames() {
        let expected: [Int: String] = [1: "1-1", 2: "1-2", 4: "1-4", 5: "2-1", 8: "2-4", 11: "2-7", 12: "3-1", 38: "6-6"]
        for (n, name) in expected { XCTAssertEqual(Rounds.name(ordinal: n), name, "n=\(n)") }
    }

    /// Draft at 1, 8, 15, 22, 29, 36 and combat elsewhere.
    private func goodKinds(_ count: Int) -> [Phase] {
        (1...count).map { n in (n == 1 || (n >= 5 && (n - 5) % 7 == 3)) ? .draft : .combat }
    }

    func testValidSequenceGetsNames() {
        let names = Rounds.names(for: goodKinds(38))
        XCTAssertEqual(names?.count, 38)
        XCTAssertEqual(names?[0], "1-1")
        XCTAssertEqual(names?[7], "2-4")
        XCTAssertEqual(names?[37], "6-6")
    }

    func testRuleViolationGivesNilForTheWholeMatch() {
        var kinds = goodKinds(12)
        kinds[2] = .draft  // Draft at 1-3.
        XCTAssertNil(Rounds.names(for: kinds))
        var missing = goodKinds(12)
        missing[7] = .combat  // No draft at 2-4.
        XCTAssertNil(Rounds.names(for: missing))
        var first = goodKinds(12)
        first[0] = .combat  // No draft at 1-1.
        XCTAssertNil(Rounds.names(for: first))
        var fourth = goodKinds(12)
        fourth[3] = .draft  // 1-4 is not a draft slot.
        XCTAssertNil(Rounds.names(for: fourth))
    }

    func testTimelineLabelsUseQuestionMarkOnViolation() {
        let marks = [PhaseMark(at: 1, phase: .combat), PhaseMark(at: 2, phase: .combat)]
        let timeline = RoundTimeline(marks: marks)
        XCTAssertFalse(timeline.namesValid)
        XCTAssertEqual(timeline.rounds.map(\.name), [nil, nil])
        XCTAssertEqual(timeline.label(ordinal: 2), "?(2)")
    }

    func testEventAssignmentUsesTheFirstMarkAtOrAfterTheEvent() {
        // A mark is the END of its phase: draft@10 | planning@20 combat@30 | planning@40 (combat running).
        let timeline = RoundTimeline(marks: [
            PhaseMark(at: 10, phase: .draft), PhaseMark(at: 20, phase: .planning),
            PhaseMark(at: 30, phase: .combat), PhaseMark(at: 40, phase: .planning),
        ])
        XCTAssertEqual(timeline.rounds.count, 3)  // The running combat is a round.
        XCTAssertEqual(timeline.rounds[2].kind, .combat)
        XCTAssertNil(timeline.rounds[2].endAt)
        XCTAssertEqual(timeline.rounds[2].planningAt, 40)
        XCTAssertEqual(timeline.ordinal(forEventAt: 5), 1)  // Before the first mark.
        XCTAssertEqual(timeline.ordinal(forEventAt: 10), 1)  // Same time counts.
        XCTAssertEqual(timeline.ordinal(forEventAt: 15), 2)  // After the draft: the next round.
        XCTAssertEqual(timeline.ordinal(forEventAt: 25), 2)
        XCTAssertEqual(timeline.ordinal(forEventAt: 30), 2)
        XCTAssertEqual(timeline.ordinal(forEventAt: 35), 3)  // No later mark: next ordinal.
        XCTAssertEqual(timeline.ordinal(forEventAt: 45), 3)
        XCTAssertNil(RoundTimeline(marks: []).ordinal(forEventAt: 1))
    }

    func testRunningRoundIsCountedForNaming() {
        // draft, combat, then planning: the third round is a combat (1-3), so the names stay valid.
        let timeline = RoundTimeline(marks: [
            PhaseMark(at: 0, phase: .draft), PhaseMark(at: 10, phase: .planning),
            PhaseMark(at: 20, phase: .combat), PhaseMark(at: 30, phase: .planning),
        ])
        XCTAssertTrue(timeline.namesValid)
        XCTAssertEqual(timeline.rounds.map(\.name), ["1-1", "1-2", "1-3"])
        // A lone planning mark would make round 1 a combat: the naming rule breaks.
        XCTAssertFalse(RoundTimeline(marks: [PhaseMark(at: 0, phase: .planning)]).namesValid)
    }

    func testGapOverSixtySecondsBreaksNames() {
        let ok = RoundTimeline(marks: [PhaseMark(at: 0, phase: .draft), PhaseMark(at: 60_000, phase: .combat)])
        XCTAssertTrue(ok.namesValid)
        let bad = RoundTimeline(marks: [PhaseMark(at: 0, phase: .draft), PhaseMark(at: 60_001, phase: .combat)])
        XCTAssertFalse(bad.namesValid)
        XCTAssertEqual(bad.label(ordinal: 1), "?(1)")
    }

    func testTwoPlanningMarksInARowBreakNames() {
        let marks = [(0, Phase.draft), (7, .planning), (20, .combat), (38, .planning), (70, .planning), (90, .combat)]
            .map { PhaseMark(at: Int64($0.0) * 1000, phase: $0.1) }
        XCTAssertTrue(RoundTimeline(marks: Array(marks.prefix(4))).namesValid)
        XCTAssertFalse(RoundTimeline(marks: marks).namesValid)
    }

    /// draft@10 | planning@20 combat@30 | planning@40 combat@50 | planning@60 (running) | end@70
    private func playedMatch(_ store: Store) throws {
        let tracker = MatchTracker(store: store)
        feed([
            L.gameId(sec(0), 1), L.gameplayStart(sec(1)),
            L.draft(sec(10)), L.purchase(sec(11), "Aatrox19", actor: 1),
            L.planning(sec(20)), L.purchase(sec(21), "Zoe19", actor: 2),
            L.combat(sec(30)), L.purchase(sec(31), "Zoe19", actor: 3), L.itemDrop(sec(32)),
            L.planning(sec(40)), L.purchase(sec(41), "Neeko19", actor: 4),
            L.combat(sec(50)),
            L.planning(sec(60)), L.purchase(sec(61), "Kayn19", actor: 5),
            L.gameplayEnd(sec(70)),
        ], to: tracker)
    }

    private func snap(_ store: Store, at: Double, health: Int, champ: String, sha: String, match: String = "1") throws {
        let json = snapshotJSON(gameId: Int64(match)!, players: [("me", health), ("other", 1)], champ: champ)
        _ = try store.saveSnapshot(
            matchId: match, at: baseEpochMs + sec(at), gameSeconds: nil, sha256: sha, rawJSON: json,
            queueType: nil, setName: nil)
    }

    func testReportAssignsEventsToTheRoundThatTheyEnd() throws {
        let store = try makeStore()
        try playedMatch(store)
        let report = try XCTUnwrap(try store.matchReport(id: "1", mePUUID: nil))
        XCTAssertTrue(report.namesValid)
        XCTAssertEqual(report.rounds.map(\.label), ["1-1", "1-2", "1-3", "1-4"])
        XCTAssertEqual(report.summary.roundCount, 4)  // Includes the running combat.
        XCTAssertEqual(report.rounds[0].purchases.count, 0)
        // 11 s and 21 s end in combat@30 (round 2); the item drop at 32 s is in round 3.
        XCTAssertEqual(report.rounds[1].purchases.map(\.champion), ["DA_Aatrox19", "DA_Zoe19"])
        XCTAssertEqual(report.rounds[1].itemDrops.count, 0)
        XCTAssertEqual(report.rounds[2].purchases.map(\.champion), ["DA_Zoe19", "DA_Neeko19"])
        XCTAssertEqual(report.rounds[2].itemDrops.count, 1)
        XCTAssertEqual(report.rounds[3].purchases.map(\.champion), ["DA_Kayn19"])
        XCTAssertEqual(report.rounds[3].kind, .combat)
    }

    func testBattleBoardUsesSnapshotNearPlanningMarkNotExtraOnes() throws {
        let store = try makeStore()
        try playedMatch(store)
        try snap(store, at: 20.002, health: 80, champ: "DA_Battle2", sha: "a")
        try snap(store, at: 27.0, health: 79, champ: "DA_Extra", sha: "b")  // Saved when someone left.
        try snap(store, at: 40.003, health: 70, champ: "DA_Battle3", sha: "c")
        try snap(store, at: 45.0, health: 68, champ: "DA_Extra", sha: "d")  // Saved during preparation.
        try snap(store, at: 60.002, health: 60, champ: "DA_Battle4", sha: "e")
        try snap(store, at: 65.0, health: 55, champ: "DA_Extra", sha: "f")  // Saved after the last combat.
        let report = try XCTUnwrap(try store.matchReport(id: "1", mePUUID: "me"))
        let r = report.rounds
        XCTAssertNil(r[0].board)  // Draft has no battle.
        XCTAssertEqual(r[1].board?.first?.championName, "DA_Battle2")
        XCTAssertEqual(r[2].board?.first?.championName, "DA_Battle3")
        XCTAssertEqual(r[3].board?.first?.championName, "DA_Battle4")
        XCTAssertEqual(r.map(\.healthBefore), [nil, 80, 70, 60])
        // After = next combat's health before it. The last one: last snapshot > 2 s after its planning mark.
        XCTAssertEqual(r.map(\.healthAfter), [nil, 70, 60, 55])
    }

    func testMissingSnapshotsLeaveHealthEmpty() throws {
        let store = try makeStore()
        try playedMatch(store)
        try snap(store, at: 20.001, health: 80, champ: "DA_Battle2", sha: "a")
        // Nothing near the planning marks at 40 s and 60 s.
        try snap(store, at: 50.0, health: 66, champ: "DA_Extra", sha: "b")
        let report = try XCTUnwrap(try store.matchReport(id: "1", mePUUID: "me"))
        XCTAssertEqual(report.rounds.map(\.healthBefore), [nil, 80, nil, nil])
        XCTAssertEqual(report.rounds.map(\.healthAfter), [nil, nil, nil, nil])
        // Planning marks 20, 40, 60: only the first has a snapshot within 2 s.
        XCTAssertEqual(report.summary.planningCount, 3)
        XCTAssertEqual(report.summary.coveredPlanningCount, 1)
        let listed = try XCTUnwrap(try store.listMatches().first)
        XCTAssertEqual(listed.planningCount, 3)
        XCTAssertEqual(listed.coveredPlanningCount, 1)
        XCTAssertEqual(listed.roundCount, 4)
    }

    func testMatchWithoutPhasesHasNoRounds() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        feed([L.gameId(sec(0), 3), L.gameplayStart(sec(1)), L.purchase(sec(2)), L.gameplayEnd(sec(9))], to: tracker)
        let report = try XCTUnwrap(try store.matchReport(id: "3", mePUUID: nil))
        XCTAssertTrue(report.rounds.isEmpty)
        XCTAssertEqual(report.loose?.purchases.count, 1)
        XCTAssertEqual(report.summary.roundCount, 0)
        XCTAssertEqual(try store.listMatches().count, 1)
    }
}
