import Foundation
import XCTest
@testable import RecorderCore

final class SnapshotTests: TempDirTestCase {
    private var seen: [SnapshotFile] = []

    private func makeWatcher() -> SnapshotWatcher {
        SnapshotWatcher(path: tmp.appendingPathComponent("TFTEoGStats.json").path) { [unowned self] in
            self.seen.append($0)
        }
    }

    func testExistingFileIsReadOnceAtStart() throws {
        try write(snapshotJSON(gameId: 5, players: [("p1", 80)]), to: "TFTEoGStats.json")
        let watcher = makeWatcher()
        watcher.poll()
        watcher.poll()
        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual(seen[0].parsed.gameId, 5)
        XCTAssertEqual(seen[0].parsed.queueType, "RANKED_TFT")
        XCTAssertEqual(seen[0].parsed.setName, "TFTSet19")
        XCTAssertEqual(seen[0].parsed.players.first?.health, 80)
        XCTAssertEqual(seen[0].sha256.count, 64)
    }

    func testBrokenJSONIsRetriedAndNotMarkedSeen() throws {
        let watcher = makeWatcher()
        let url = tmp.appendingPathComponent("TFTEoGStats.json")
        let good = snapshotJSON(gameId: 5, players: [("p1", 70)])
        let broken = String(good.dropLast()) + " "  // Same size, not valid JSON.
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        try write(broken, to: "TFTEoGStats.json")
        try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
        var before = stat()
        XCTAssertEqual(stat(url.path, &before), 0)
        watcher.poll()
        watcher.poll()
        XCTAssertEqual(seen.count, 0)
        // Fix the content in place: same inode, same size, same mtime.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(good.utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
        var after = stat()
        XCTAssertEqual(stat(url.path, &after), 0)
        XCTAssertEqual(before.st_ino, after.st_ino)
        XCTAssertEqual(before.st_size, after.st_size)
        XCTAssertEqual(before.st_mtimespec.tv_sec, after.st_mtimespec.tv_sec)
        XCTAssertEqual(before.st_mtimespec.tv_nsec, after.st_mtimespec.tv_nsec)
        watcher.poll()
        XCTAssertEqual(seen.count, 1)
        watcher.poll()
        XCTAssertEqual(seen.count, 1)
    }

    func testReplacedFileIsReadAgain() throws {
        let watcher = makeWatcher()
        let path = tmp.appendingPathComponent("TFTEoGStats.json")
        let json = snapshotJSON(gameId: 5, players: [("p1", 70)])
        try write(json, to: "TFTEoGStats.json")
        watcher.poll()
        // New inode, same size and content.
        try write(json, to: "tmp.json")
        _ = try FileManager.default.replaceItemAt(path, withItemAt: tmp.appendingPathComponent("tmp.json"))
        watcher.poll()
        XCTAssertEqual(seen.count, 2)
        XCTAssertEqual(seen[0].sha256, seen[1].sha256)
    }

    func testRequiredFields() throws {
        let watcher = makeWatcher()
        try write("{\"gameId\":0,\"statsBlock\":{\"players\":[]}}", to: "TFTEoGStats.json")
        watcher.poll()
        try write("{\"gameId\":9}", to: "TFTEoGStats.json")
        watcher.poll()
        XCTAssertEqual(seen.count, 0)
        try write("{\"gameId\":9,\"statsBlock\":{\"players\":[]},\"newField\":{\"a\":1}}", to: "TFTEoGStats.json")
        watcher.poll()
        XCTAssertEqual(seen.count, 1)
    }

    func testSnapshotBeforeLogCreatesMatchAndIsDeduplicated() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        try write(snapshotJSON(gameId: 42, players: [("p1", 60)]), to: "TFTEoGStats.json")
        let watcher = SnapshotWatcher(path: tmp.appendingPathComponent("TFTEoGStats.json").path) {
            tracker.handle(snapshot: $0)
        }
        watcher.poll()
        XCTAssertEqual(try counts(store), [1, 0, 1])
        XCTAssertNil(try store.match(id: "42")?.startedAt)
        XCTAssertEqual(try store.match(id: "42")?.queueType, "RANKED_TFT")
        // The same content again adds nothing.
        let again = SnapshotWatcher(path: tmp.appendingPathComponent("TFTEoGStats.json").path) {
            tracker.handle(snapshot: $0)
        }
        again.poll()
        XCTAssertEqual(try counts(store), [1, 0, 1])
        // The log then fills in the start.
        feed([L.gameId(sec(0), 42), L.gameplayStart(sec(1)), L.gameplayEnd(sec(9))], to: tracker)
        XCTAssertEqual(try store.match(id: "42")?.startedAt, baseEpochMs + sec(1))
        XCTAssertEqual(try store.matchCount(), 1)
    }

    func testSnapshotAtIsFileMtime() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        try write(snapshotJSON(gameId: 42, players: [("p1", 60)]), to: "TFTEoGStats.json")
        let url = tmp.appendingPathComponent("TFTEoGStats.json")
        let when = Date(timeIntervalSince1970: 1_700_000_123.456)
        try FileManager.default.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
        SnapshotWatcher(path: url.path) { tracker.handle(snapshot: $0) }.poll()
        let at = try store.rows("SELECT at FROM board_snapshot") { $0.int(0) }
        XCTAssertEqual(at.count, 1)
        XCTAssertEqual(Double(at[0]), 1_700_000_123_456, accuracy: 2)
    }
}
