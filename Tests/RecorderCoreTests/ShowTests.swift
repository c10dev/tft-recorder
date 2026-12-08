import Foundation
import XCTest
@testable import RecorderCore

final class ShowTests: TempDirTestCase {
    private let hour: Int64 = 3_600_000

    func testOpenMatchIsRefused() throws {
        let store = try makeStore()
        try store.beginMatch(id: "1", at: 1000)
        XCTAssertEqual(try store.resolveShow("1", now: 2000), .notFinished("1"))
        XCTAssertEqual(try store.resolveShow("last", now: 2000), .noneViewable)
        XCTAssertEqual(try store.resolveShow("nope", now: 2000), .notFound)
    }

    func testLogClosedWaitsSixtyMinutes() throws {
        let store = try makeStore()
        try store.beginMatch(id: "1", at: 1000)
        try store.endMatch(id: "1", at: 5000, reason: "log_closed")
        XCTAssertEqual(try store.resolveShow("1", now: 5000 + hour - 1), .waitingForReconnect("1"))
        XCTAssertEqual(try store.resolveShow("1", now: 5000 + hour), .ok("1"))
    }

    func testLastIsNewestViewableMatch() throws {
        let store = try makeStore()
        try store.beginMatch(id: "old", at: 1000)
        try store.endMatch(id: "old", at: 2000, reason: "left")
        try store.beginMatch(id: "mid", at: 3000)
        try store.endMatch(id: "mid", at: 4000, reason: "left")
        try store.beginMatch(id: "live", at: 5000)  // In progress, newest.
        XCTAssertEqual(try store.resolveShow("last", now: 10_000), .ok("mid"))
        try store.beginMatch(id: "cut", at: 6000)
        try store.endMatch(id: "cut", at: 7000, reason: "log_closed")
        XCTAssertEqual(try store.resolveShow("last", now: 8000), .ok("mid"))
        XCTAssertEqual(try store.resolveShow("last", now: 7000 + hour), .ok("cut"))
    }

    private func save(_ store: Store, match: String, sha: String, players: [String]) throws {
        let json = snapshotJSON(gameId: Int64(match)!, players: players.map { ($0, 50) })
        _ = try store.saveSnapshot(
            matchId: match, at: 1, gameSeconds: nil, sha256: sha, rawJSON: json, queueType: nil, setName: nil)
    }

    func testFindMeNeedsTwoMatchesAndOneCommonPlayer() throws {
        let store = try makeStore()
        guard case .unknown = try store.findMe() else { return XCTFail("no snapshots") }
        try save(store, match: "1", sha: "a", players: ["me", "x1", "x2"])
        guard case .unknown = try store.findMe() else { return XCTFail("one match") }
        // Two snapshots of the same match do not count as two matches.
        try save(store, match: "1", sha: "b", players: ["me", "x1"])
        guard case .unknown = try store.findMe() else { return XCTFail("same match twice") }
        try save(store, match: "2", sha: "c", players: ["me", "x2", "x3"])
        guard case .unknown = try store.findMe() else { return XCTFail("two commons: me and x2") }
        try save(store, match: "3", sha: "d", players: ["me", "x4"])
        XCTAssertEqual(try store.findMe(), .found("me"))
    }

    func testFindMeIsUnknownWithoutCommonPlayer() throws {
        let store = try makeStore()
        try save(store, match: "1", sha: "a", players: ["a", "b"])
        try save(store, match: "2", sha: "b", players: ["c", "d"])
        guard case .unknown = try store.findMe() else { return XCTFail("no common") }
    }

    func testEmptyPUUIDIsNotACandidate() throws {
        let store = try makeStore()
        try save(store, match: "1", sha: "a", players: ["", "me", "x"])
        try save(store, match: "2", sha: "b", players: ["", "me", "y"])
        XCTAssertEqual(try store.findMe(), .found("me"))
    }

    func testMatchWithoutLogShowsAsNoLogAndIsRefused() throws {
        let store = try makeStore()
        try save(store, match: "9", sha: "a", players: ["me"])  // Snapshot first: no started_at.
        let summary = try XCTUnwrap(try store.match(id: "9"))
        XCTAssertNil(summary.startedAt)
        XCTAssertEqual(summary.statusLabel, "로그 없음")
        XCTAssertEqual(try store.resolveShow("9", now: 10_000_000_000), .notFinished("9"))
        XCTAssertEqual(try store.resolveShow("last", now: 10_000_000_000), .noneViewable)
    }
}
