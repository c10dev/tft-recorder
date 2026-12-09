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
        XCTAssertEqual(try store.rows("PRAGMA user_version") { $0.int(0) }, [4])
        XCTAssertEqual(try store.matchCount(), 1)
        XCTAssertEqual(try store.eventCount(), 1)
        let names = try tableNames(store)
        for t in ["screen_analysis", "reading", "augment_offer", "augment_pick", "key_frame", "trait_scan", "trait_reading"] {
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
        XCTAssertEqual(try store.rows("PRAGMA user_version") { $0.int(0) }, [4])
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

    func testFreshDatabaseGoesToVersion4WithoutABackup() throws {
        let store = try makeStore()
        XCTAssertEqual(try store.rows("PRAGMA user_version") { $0.int(0) }, [4])
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupPath))
        XCTAssertTrue(try tableNames(store).contains("key_frame"))
    }

    func testOpeningAVersion4DatabaseAgainChangesNothing() throws {
        try makeVersion1()
        _ = try Store(dataDir: dataDir)
        try FileManager.default.removeItem(atPath: backupPath)
        let again = try Store(dataDir: dataDir)
        XCTAssertEqual(try again.matchCount(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupPath), "no new copy for a version 4 database")
    }

    func testTheOldTablesAreUnchangedByTheUpgrade() throws {
        try makeVersion1()
        let store = try Store(dataDir: dataDir)
        let sql = try store.rows("SELECT sql FROM sqlite_master WHERE name = 'event'") { $0.text(0) }.first ?? ""
        XCTAssertTrue(sql.contains("UNIQUE(match_id, at, kind, subject, actor, detail)"))
        XCTAssertEqual(try store.rows("SELECT subject FROM event") { $0.text(0) }, ["DA_Zoe19"])
    }

    private var backup2Path: String { dataDir.appendingPathComponent(Store.backupFileName(version: 2)).path }

    /// A version 2 database: a current database with the trait tables removed and one analysis row.
    private func makeVersion2(extra: String = "") throws {
        do {
            let store = try Store(dataDir: dataDir)
            try store.beginMatch(id: "7", at: 1000)
            try store.exec("""
            INSERT INTO screen_analysis(match_id, analyzed_at, reader_version, state, frames, hud_frames, stage_mismatch,
              verified, match_ended_at, last_frame_at, names_valid) VALUES('7', 5, 3, 'done', 1, 1, 0, 1, 0, 0, 1)
            """)
            try store.exec("DROP TABLE placement; DROP TABLE placement_scan; DROP TABLE trait_scan; DROP TABLE trait_reading; PRAGMA user_version=2")
            store.closeDatabase()
        }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, extra, nil, nil, nil), SQLITE_OK)
    }

    func testFreshDatabaseHasTheTraitTables() throws {
        let store = try makeStore()
        XCTAssertTrue(try tableNames(store).isSuperset(of: ["trait_scan", "trait_reading"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup2Path))
    }

    func testVersion1GoesToVersion4WithTheVersion1CopyOnly() throws {
        try makeVersion1()
        let store = try Store(dataDir: dataDir)
        XCTAssertEqual(try store.rows("PRAGMA user_version") { $0.int(0) }, [4])
        XCTAssertTrue(try tableNames(store).isSuperset(of: ["screen_analysis", "trait_scan", "trait_reading"]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup2Path))
    }

    func testVersion2GoesToVersion4WithACopyAndKeepsItsRows() throws {
        try makeVersion2()
        let store = try Store(dataDir: dataDir)
        XCTAssertEqual(try store.rows("PRAGMA user_version") { $0.int(0) }, [4])
        XCTAssertEqual(try store.screenAnalysis(matchId: "7")?.analyzedAt, 5)
        XCTAssertEqual(try store.matchCount(), 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup2Path))
        XCTAssertEqual(version(of: backup2Path), 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupPath))
        var st = stat()
        XCTAssertEqual(stat(backup2Path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
    }

    func testAnExistingVersion2CopyIsNotReplaced() throws {
        try makeVersion2()
        try Data("keep me".utf8).write(to: URL(fileURLWithPath: backup2Path))
        _ = try Store(dataDir: dataDir)
        XCTAssertEqual(try String(contentsOfFile: backup2Path, encoding: .utf8), "keep me")
    }

    func testAFailedUpgradeFromVersion2LeavesVersion2() throws {
        try makeVersion2(extra: "CREATE TABLE trait_reading(x INTEGER);")
        XCTAssertThrowsError(try Store(dataDir: dataDir))
        XCTAssertEqual(version(of: dbPath), 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup2Path))
    }

    func testNoUpgradeFromVersion2WithoutACopy() throws {
        try makeVersion2()
        let blocker = URL(fileURLWithPath: backup2Path + ".tmp-\(getpid())")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocker.appendingPathComponent("file"))
        XCTAssertThrowsError(try Store(dataDir: dataDir))
        XCTAssertEqual(version(of: dbPath), 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup2Path))
    }

    private var backup3Path: String { dataDir.appendingPathComponent(Store.backupFileName(version: 3)).path }

    /// A version 3 database: a current database with the placement tables removed and one analysis row.
    private func makeVersion3(extra: String = "") throws {
        do {
            let store = try Store(dataDir: dataDir)
            try store.beginMatch(id: "7", at: 1000)
            try store.exec("""
            INSERT INTO screen_analysis(match_id, analyzed_at, reader_version, state, frames, hud_frames, stage_mismatch,
              verified, match_ended_at, last_frame_at, names_valid) VALUES('7', 5, 3, 'done', 1, 1, 0, 1, 0, 0, 1)
            """)
            try store.exec("""
            INSERT INTO trait_scan(match_id, analyzed_at, trait_version) VALUES('7', 5, 1);
            DROP TABLE placement; DROP TABLE placement_scan; PRAGMA user_version=3
            """)
            store.closeDatabase()
        }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, extra, nil, nil, nil), SQLITE_OK)
    }

    func testFreshDatabaseHasThePlacementTables() throws {
        let store = try makeStore()
        XCTAssertTrue(try tableNames(store).isSuperset(of: ["placement_scan", "placement"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup3Path))
    }

    func testVersion3GoesToVersion4WithACopyAndKeepsItsRows() throws {
        try makeVersion3()
        let store = try Store(dataDir: dataDir)
        XCTAssertEqual(try store.rows("PRAGMA user_version") { $0.int(0) }, [4])
        XCTAssertEqual(try store.screenAnalysis(matchId: "7")?.analyzedAt, 5)
        XCTAssertEqual(try store.rows("SELECT COUNT(*) FROM trait_scan") { $0.int(0) }, [1])
        XCTAssertTrue(try tableNames(store).isSuperset(of: ["placement_scan", "placement"]))
        XCTAssertEqual(try store.placementPending(), ["7"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup3Path))
        XCTAssertEqual(version(of: backup3Path), 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup2Path))
        var st = stat()
        XCTAssertEqual(stat(backup3Path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
    }

    func testVersion1GoesThroughToVersion4() throws {
        try makeVersion1()
        let store = try Store(dataDir: dataDir)
        XCTAssertTrue(try tableNames(store).isSuperset(of: ["trait_scan", "placement"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup3Path))
    }

    func testAnExistingVersion3CopyIsNotReplaced() throws {
        try makeVersion3()
        try Data("keep me".utf8).write(to: URL(fileURLWithPath: backup3Path))
        _ = try Store(dataDir: dataDir)
        XCTAssertEqual(try String(contentsOfFile: backup3Path, encoding: .utf8), "keep me")
    }

    func testAFailedUpgradeFromVersion3LeavesVersion3() throws {
        try makeVersion3(extra: "CREATE TABLE placement(x INTEGER);")
        XCTAssertThrowsError(try Store(dataDir: dataDir))
        XCTAssertEqual(version(of: dbPath), 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup3Path))
    }

    func testNoUpgradeFromVersion3WithoutACopy() throws {
        try makeVersion3()
        let blocker = URL(fileURLWithPath: backup3Path + ".tmp-\(getpid())")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocker.appendingPathComponent("file"))
        XCTAssertThrowsError(try Store(dataDir: dataDir))
        XCTAssertEqual(version(of: dbPath), 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup3Path))
    }
}
