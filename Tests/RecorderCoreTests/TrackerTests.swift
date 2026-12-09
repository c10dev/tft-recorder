import Foundation
import XCTest
@testable import RecorderCore

final class TrackerTests: TempDirTestCase {
    private struct MatchRow: Equatable {
        var startedAt: Int64?
        var endedAt: Int64?
        var reason: String?
    }

    private func row(_ store: Store, _ id: String) throws -> MatchRow? {
        try store.rows("SELECT started_at, ended_at, end_reason FROM match WHERE id = ?1", [.text(id)]) {
            MatchRow(startedAt: $0.intOrNil(0), endedAt: $0.intOrNil(1), reason: $0.textOrNil(2))
        }.first
    }

    private var oneMatch: [String] {
        [
            L.gameId(sec(0), 111),
            L.gameplayStart(sec(1)),
            L.draft(sec(10)),
            L.purchase(sec(11)),
            L.planning(sec(20)),
            L.purchase(sec(21), "Zoe19", actor: 5),
            L.combat(sec(30)),
            L.itemDrop(sec(31)),
            L.gameplayEnd(sec(40)),
        ]
    }

    func testMatchEventsAndEnd() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        feed(oneMatch, to: tracker)
        try tracker.throwIfFailed()
        XCTAssertEqual(try row(store, "111"), MatchRow(startedAt: baseEpochMs + sec(1), endedAt: baseEpochMs + sec(40), reason: "left"))
        XCTAssertEqual(try store.eventCount(), 6)
    }

    func testRereadingTheSameLogIsIdempotent() throws {
        let store = try makeStore()
        for _ in 0..<3 {
            let tracker = MatchTracker(store: store)
            feed(oneMatch, to: tracker)
            tracker.logClosed()
        }
        XCTAssertEqual(try counts(store), [1, 6, 0])
        XCTAssertEqual(try row(store, "111")?.reason, "left")
        XCTAssertEqual(try row(store, "111")?.endedAt, baseEpochMs + sec(40))
    }

    func testUnknownGameIdUsesStartTime() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        feed([L.gameplayStart(sec(3)), L.purchase(sec(4)), L.gameplayEnd(sec(9))], to: tracker)
        XCTAssertNotNil(try row(store, "log-\(baseEpochMs + sec(3))"))
    }

    func testEventsOutsideAMatchAreDropped() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        feed([L.purchase(sec(1)), L.gameId(sec(2), 5), L.gameplayStart(sec(3)), L.gameplayEnd(sec(9)), L.purchase(sec(10))], to: tracker)
        XCTAssertEqual(try counts(store), [1, 0, 0])
    }

    func testGameIdLinesDuringAMatchDoNotChangeItAndGameIdIsClearedAtEnd() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        feed([
            L.gameId(sec(0), 100), L.gameplayStart(sec(1)),
            L.gameId(sec(5), 99),  // Stale id of the previous match, shown during this one.
            L.purchase(sec(6)), L.gameplayEnd(sec(20)),
            L.gameplayStart(sec(30)),  // No new id: the old one was cleared.
            L.gameplayEnd(sec(40)),
        ], to: tracker)
        XCTAssertNotNil(try row(store, "100"))
        XCTAssertNil(try row(store, "99"))
        XCTAssertNotNil(try row(store, "log-\(baseEpochMs + sec(30))"))
        XCTAssertEqual(try store.matchCount(), 2)
    }

    func testReconnectContinuesSameMatch() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        feed([
            L.gameId(sec(0), 7), L.gameplayStart(sec(1)), L.purchase(sec(5)), L.gameplayEnd(sec(10)),
            L.gameId(sec(12), 7),  // Same id again before the reconnect.
            L.gameplayStart(sec(15)), L.purchase(sec(16), "Zoe19", actor: 9),
        ], to: tracker)
        // Open again after the reconnect: the first end is cleared.
        XCTAssertEqual(try row(store, "7"), MatchRow(startedAt: baseEpochMs + sec(1), endedAt: nil, reason: nil))
        feed([L.gameplayEnd(sec(30))], to: tracker)
        XCTAssertEqual(try row(store, "7"), MatchRow(startedAt: baseEpochMs + sec(1), endedAt: baseEpochMs + sec(30), reason: "left"))
        XCTAssertEqual(try store.matchCount(), 1)
        XCTAssertEqual(try store.eventCount(), 2)
    }

    func testRereadAfterReconnectKeepsFinishedState() throws {
        let store = try makeStore()
        let lines = [
            L.gameId(sec(0), 7), L.gameplayStart(sec(1)), L.purchase(sec(5)), L.gameplayEnd(sec(10)),
            L.gameId(sec(12), 7), L.gameplayStart(sec(15)), L.purchase(sec(16), "Zoe19", actor: 9), L.gameplayEnd(sec(30)),
        ]
        for _ in 0..<2 {
            let tracker = MatchTracker(store: store)
            feed(lines, to: tracker)
            tracker.logClosed()
            XCTAssertEqual(
                try row(store, "7"),
                MatchRow(startedAt: baseEpochMs + sec(1), endedAt: baseEpochMs + sec(30), reason: "left"))
        }
        // Reading only the first part later must not shrink the end.
        let tracker = MatchTracker(store: store)
        feed(Array(lines.prefix(4)), to: tracker)
        XCTAssertEqual(try row(store, "7")?.endedAt, baseEpochMs + sec(30))
        XCTAssertEqual(try counts(store), [1, 2, 0])
    }

    func testLogClosedEndsOpenMatchAtLastEvent() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        var notices: [TrackerNotice] = []
        tracker.onNotice = { notices.append($0) }
        feed([L.gameId(sec(0), 8), L.gameplayStart(sec(1)), L.purchase(sec(5)), L.combat(sec(9))], to: tracker)
        XCTAssertNil(try row(store, "8")?.endedAt)
        tracker.logClosed()
        XCTAssertEqual(try row(store, "8"), MatchRow(startedAt: baseEpochMs + sec(1), endedAt: baseEpochMs + sec(9), reason: "log_closed"))
        XCTAssertEqual(notices.last, .matchEnded(id: "8", reason: "log_closed"))
        // A later full read of the same match upgrades it to `left`.
        let again = MatchTracker(store: store)
        feed([L.gameId(sec(0), 8), L.gameplayStart(sec(1)), L.purchase(sec(5)), L.combat(sec(9)), L.gameplayEnd(sec(9))], to: again)
        XCTAssertEqual(try row(store, "8")?.reason, "left")
    }

    func testStartedAtKeepsEarliestAndEndedAtLatest() throws {
        let store = try makeStore()
        try store.beginMatch(id: "x", at: 500)
        try store.beginMatch(id: "x", at: 100)
        try store.beginMatch(id: "x", at: 900)
        try store.endMatch(id: "x", at: 800, reason: "left")
        try store.endMatch(id: "x", at: 700, reason: "left")
        XCTAssertEqual(try row(store, "x"), MatchRow(startedAt: 100, endedAt: 800, reason: "left"))
    }

    func testBatchRollsBackOnError() throws {
        let store = try makeStore()
        struct Boom: Error {}
        XCTAssertThrowsError(try store.batch {
            try store.beginMatch(id: "a", at: 1)
            throw Boom()
        })
        XCTAssertEqual(try store.matchCount(), 0)
        try store.batch { try store.beginMatch(id: "a", at: 1) }
        XCTAssertEqual(try store.matchCount(), 1)
    }

    func testDatabaseFilePermissionsAndVersion() throws {
        let store = try makeStore()
        let dir = tmp.appendingPathComponent("data")
        var st = stat()
        XCTAssertEqual(stat(dir.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o700)
        XCTAssertEqual(stat(Store.dbPath(in: dir), &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        XCTAssertEqual(try store.rows("PRAGMA user_version") { $0.int(0) }, [4])
        XCTAssertEqual(try store.rows("PRAGMA foreign_keys") { $0.int(0) }, [1])
        XCTAssertEqual(try store.rows("PRAGMA journal_mode") { $0.text(0) }, ["wal"])
    }

    // MARK: F2, F3

    func testEndIsNotSetWhileLaterEventsExist() throws {
        // The new log (reconnect, in progress) is read first. Then the backup log with the first end.
        let store = try makeStore()
        let newLog = MatchTracker(store: store)
        feed([L.gameId(sec(12), 7), L.gameplayStart(sec(15)), L.purchase(sec(16), "Zoe19", actor: 9)], to: newLog)
        let backup = MatchTracker(store: store)
        feed([
            L.gameId(sec(0), 7), L.gameplayStart(sec(1)), L.purchase(sec(5)), L.gameplayEnd(sec(10)),
        ], to: backup)
        backup.logClosed()
        XCTAssertEqual(try row(store, "7"), MatchRow(startedAt: baseEpochMs + sec(1), endedAt: nil, reason: nil))
        // The in-progress match is not viewable.
        XCTAssertEqual(try store.resolveShow("7", now: baseEpochMs + sec(100_000)), .notFinished("7"))
    }

    func testEventAfterTheEndReopensTheMatch() throws {
        let store = try makeStore()
        try store.beginMatch(id: "x", at: 100)
        try store.endMatch(id: "x", at: 200, reason: "left")
        try store.addEvent(matchId: "x", at: 150, kind: "purchase", subject: "DA_A1")
        XCTAssertEqual(try row(store, "x")?.endedAt, 200)  // An earlier event changes nothing.
        try store.addEvent(matchId: "x", at: 300, kind: "purchase", subject: "DA_A1", actor: "b")
        XCTAssertEqual(try row(store, "x"), MatchRow(startedAt: 100, endedAt: nil, reason: nil))
    }

    // MARK: F9

    func testCredentialsLineBeatsOtherGameIdsUntilTheMatchStarts() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        feed([
            L.gameId(sec(0), 50), L.gameIdWithCredentials(sec(1), 100), L.gameId(sec(2), 99),
            L.gameplayStart(sec(3)), L.gameId(sec(4), 98), L.gameIdWithCredentials(sec(5), 97),
            L.purchase(sec(6)), L.gameplayEnd(sec(20)),
        ], to: tracker)
        XCTAssertNotNil(try row(store, "100"))
        XCTAssertEqual(try store.matchCount(), 1)
        // Values that came during the match do not carry to the next one.
        feed([L.gameplayStart(sec(30)), L.gameplayEnd(sec(40))], to: tracker)
        XCTAssertNotNil(try row(store, "log-\(baseEpochMs + sec(30))"))
        // A later credentials line replaces an earlier one. Log close clears the value.
        feed([L.gameIdWithCredentials(sec(50), 61), L.gameIdWithCredentials(sec(51), 62)], to: tracker)
        tracker.logClosed()
        feed([L.gameplayStart(sec(60)), L.gameplayEnd(sec(70))], to: tracker)
        XCTAssertNotNil(try row(store, "log-\(baseEpochMs + sec(60))"))
        feed([L.gameIdWithCredentials(sec(80), 63), L.gameId(sec(81), 64), L.gameplayStart(sec(82))], to: tracker)
        XCTAssertNotNil(try row(store, "63"))
    }

    func testStartWithoutEndUsesTheNewGameId() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        feed([
            L.gameIdWithCredentials(sec(0), 1), L.gameplayStart(sec(1)), L.purchase(sec(2), actor: 1),
            L.gameIdWithCredentials(sec(10), 2), L.gameplayStart(sec(11)), L.purchase(sec(12), actor: 2),
            L.gameplayEnd(sec(20)),
        ], to: tracker)
        XCTAssertEqual(try store.match(id: "1")?.purchaseCount, 1)
        XCTAssertEqual(try store.match(id: "2")?.purchaseCount, 1)
    }

    // MARK: F11

    func testFailedCommitRollsBack() throws {
        let store = try makeStore()
        XCTAssertThrowsError(try store.batch {
            try store.beginMatch(id: "a", at: 1)
            try store.exec("PRAGMA defer_foreign_keys=ON")
            try store.addEvent(matchId: "missing", at: 2, kind: "purchase", subject: "DA_A1")
        })
        // The transaction is closed: a new batch can start and nothing was kept.
        XCTAssertEqual(try store.matchCount(), 0)
        try store.batch { try store.beginMatch(id: "b", at: 1) }
        XCTAssertEqual(try store.matchCount(), 1)
    }

    // MARK: F4

    func testBackupImportContinuesAfterAFailingFile() throws {
        let logDir = tmp.appendingPathComponent("logs")
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        // A directory with a backup name cannot be read.
        try FileManager.default.createDirectory(
            at: logDir.appendingPathComponent("TFT-backup-1.log"), withIntermediateDirectories: true)
        let good = ([L.gameId(sec(0), 11), L.gameplayStart(sec(1)), L.purchase(sec(2)), L.gameplayEnd(sec(9))]).joined(separator: "\n") + "\n"
        try Data(good.utf8).write(to: logDir.appendingPathComponent("TFT-backup-2.log"))
        try Data("not a backup\n".utf8).write(to: logDir.appendingPathComponent("TFT.log"))  // Never read.
        let store = try makeStore()
        let result = LogImporter.importBackups(in: logDir, into: store)
        XCTAssertEqual(result.matches, ["11"])
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(result.failures[0].hasPrefix("TFT-backup-1.log"))
        XCTAssertEqual(try counts(store), [1, 1, 0])
        // Reading again changes nothing.
        _ = LogImporter.importBackups(in: logDir, into: store)
        XCTAssertEqual(try counts(store), [1, 1, 0])
    }
}
