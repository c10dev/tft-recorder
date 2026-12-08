import Foundation
import SQLite3
import XCTest
@testable import RecorderCore

final class MigrationTests: TempDirTestCase {
    private var dataDir: URL { tmp.appendingPathComponent("data") }
    private var dbPath: String { Store.dbPath(in: dataDir) }
    private var backupPath: String { dataDir.appendingPathComponent(Store.backupFileName).path }

    /// A database like the one of the first release: version 1 with a match and an event.
    private func makeVersion1(extra: String = "") throws {
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE match(id TEXT PRIMARY KEY, started_at INTEGER, ended_at INTEGER,
          end_reason TEXT CHECK(end_reason IN ('left','log_closed')), queue_type TEXT, set_name TEXT);
        CREATE TABLE event(id INTEGER PRIMARY KEY, match_id TEXT NOT NULL REFERENCES match(id), at INTEGER NOT NULL,
          kind TEXT NOT NULL CHECK(kind IN ('phase','purchase','star_up','item_drop')),
          subject TEXT NOT NULL, actor TEXT NOT NULL DEFAULT '', detail TEXT NOT NULL DEFAULT '',
          source TEXT NOT NULL DEFAULT 'log', UNIQUE(match_id, at, kind, subject, actor, detail));
        CREATE TABLE board_snapshot(id INTEGER PRIMARY KEY, match_id TEXT NOT NULL REFERENCES match(id), at INTEGER NOT NULL,
          game_seconds INTEGER, sha256 TEXT NOT NULL, raw_json TEXT NOT NULL, UNIQUE(match_id, sha256));
        INSERT INTO match(id, started_at, ended_at, end_reason) VALUES('7', 1000, 2000, 'left');
        INSERT INTO event(match_id, at, kind, subject) VALUES('7', 1500, 'purchase', 'DA_Zoe19');
        \(extra)
        PRAGMA user_version=1;
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        chmod(dbPath, 0o600)
    }

    private func version(of path: String) -> Int {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : -1
    }

    private func tableNames(_ store: Store) throws -> Set<String> {
        Set(try store.rows("SELECT name FROM sqlite_master WHERE type = 'table'") { $0.text(0) })
    }

    func testVersion1UpgradesAndKeepsItsRows() throws {
        try makeVersion1()
        let store = try Store(dataDir: dataDir)
        XCTAssertEqual(try store.rows("PRAGMA user_version") { $0.int(0) }, [2])
        XCTAssertEqual(try store.matchCount(), 1)
        XCTAssertEqual(try store.eventCount(), 1)
        let names = try tableNames(store)
        for t in ["screen_analysis", "reading", "augment_offer", "augment_pick", "key_frame"] {
            XCTAssertTrue(names.contains(t), t)
        }
    }

    func testBackupOfVersion1IsMadeBeforeTheUpgrade() throws {
        try makeVersion1()
        _ = try Store(dataDir: dataDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupPath))
        XCTAssertEqual(version(of: backupPath), 1)
        var st = stat()
        XCTAssertEqual(stat(backupPath, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(backupPath, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM event", -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(stmt, 0), 1)
    }

    func testAnExistingBackupIsNotReplaced() throws {
        try makeVersion1()
        try Data("keep me".utf8).write(to: URL(fileURLWithPath: backupPath))
        let store = try Store(dataDir: dataDir)
        XCTAssertEqual(try store.rows("PRAGMA user_version") { $0.int(0) }, [2])
        XCTAssertEqual(try String(contentsOfFile: backupPath, encoding: .utf8), "keep me")
    }

    func testAFailedUpgradeLeavesVersion1() throws {
        // A table with a name of schema 2 makes `CREATE TABLE` fail inside the transaction.
        try makeVersion1(extra: "CREATE TABLE reading(x INTEGER);")
        XCTAssertThrowsError(try Store(dataDir: dataDir))
        XCTAssertEqual(version(of: dbPath), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupPath), "the copy was made before the try")
        // The rows are still there.
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM match", -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        XCTAssertEqual(sqlite3_step(stmt), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(stmt, 0), 1)
    }

    func testNoUpgradeWithoutABackup() throws {
        try makeVersion1()
        // The temporary name of the copy is taken by a folder, so `VACUUM INTO` cannot write it.
        let blocker = URL(fileURLWithPath: backupPath + ".tmp-\(getpid())")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocker.appendingPathComponent("file"))
        XCTAssertThrowsError(try Store(dataDir: dataDir))
        XCTAssertEqual(version(of: dbPath), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupPath))
    }

    func testFreshDatabaseGoesToVersion2WithoutABackup() throws {
        let store = try makeStore()
        XCTAssertEqual(try store.rows("PRAGMA user_version") { $0.int(0) }, [2])
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupPath))
        XCTAssertTrue(try tableNames(store).contains("key_frame"))
    }

    func testOpeningAVersion2DatabaseAgainChangesNothing() throws {
        try makeVersion1()
        _ = try Store(dataDir: dataDir)
        try FileManager.default.removeItem(atPath: backupPath)
        let again = try Store(dataDir: dataDir)
        XCTAssertEqual(try again.matchCount(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupPath), "no new copy for a version 2 database")
    }

    func testTheOldTablesAreUnchangedByTheUpgrade() throws {
        try makeVersion1()
        let store = try Store(dataDir: dataDir)
        let sql = try store.rows("SELECT sql FROM sqlite_master WHERE name = 'event'") { $0.text(0) }.first ?? ""
        XCTAssertTrue(sql.contains("UNIQUE(match_id, at, kind, subject, actor, detail)"))
        XCTAssertEqual(try store.rows("SELECT subject FROM event") { $0.text(0) }, ["DA_Zoe19"])
    }
}
