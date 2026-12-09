import Foundation
import SQLite3

public struct StoreError: Error, CustomStringConvertible {
    public let message: String
    public init(message: String) { self.message = message }
    public var description: String { message }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum SQLValue {
    case int(Int64)
    case text(String)
    case real(Double)
    case null

    static func realText(_ value: Double?) -> SQLValue { value.map { .real($0) } ?? .null }
    static func opt(_ value: Int64?) -> SQLValue { value.map { .int($0) } ?? .null }
    static func opt(_ value: String?) -> SQLValue { value.map { .text($0) } ?? .null }
}

struct Row {
    let stmt: OpaquePointer
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
    func intOrNil(_ i: Int32) -> Int64? {
        sqlite3_column_type(stmt, i) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, i)
    }
    func text(_ i: Int32) -> String { textOrNil(i) ?? "" }
    func textOrNil(_ i: Int32) -> String? {
        guard let c = sqlite3_column_text(stmt, i) else { return nil }
        return String(cString: c)
    }
}

// MARK: - Read models

public struct MatchSummary: Equatable, Sendable {
    public var id: String
    public var startedAt: Int64?
    public var endedAt: Int64?
    public var endReason: String?
    public var queueType: String?
    public var roundCount: Int
    public var purchaseCount: Int
    /// Number of `planning` marks.
    public var planningCount: Int
    /// Number of `planning` marks with a snapshot within 2 seconds.
    public var coveredPlanningCount: Int
    public var snapshotCount: Int

    /// Status text of `list`.
    public var statusLabel: String {
        if startedAt == nil { return "로그 없음" }
        guard endedAt != nil else { return "진행 중" }
        return endReason == "log_closed" ? "기록 끊김" : "끝남"
    }
}

public enum ShowTarget: Equatable, Sendable {
    case ok(String)
    case notFound
    /// No `ended_at` yet.
    case notFinished(String)
    /// `log_closed` less than 60 minutes ago.
    case waitingForReconnect(String)
    /// `last` found no viewable match.
    case noneViewable
}

public enum MeResult: Equatable, Sendable {
    case found(String)
    case unknown(String)
}

/// What the screenshots showed in one round.
public struct RoundScreen: Sendable {
    public var goldStart: Int?
    public var goldEnd: Int?
    public var levelStart: Int?
    public var levelEnd: Int?
    /// Shops that showed a card which the previous shop did not have.
    public var newShops: Int = 0
    /// Offered names in the order they were seen. Only in augment rounds.
    public var offers: [[String]] = []
    public var pick: PickRow?
    /// The pick number of an augment round, or nil.
    public var pickNo: Int?
    /// The trait panel of the last planning screenshot of the round.
    public var traits: [TraitRow] = []
    /// The units of the last planning screenshot of the round.
    public var placement: [PlacementRow] = []
}

public struct RoundReport: Sendable {
    public var ordinal: Int
    public var label: String
    /// nil for a round that the log has not closed yet.
    public var kind: Phase?
    public var purchases: [(champion: String, count: Int)] = []
    public var starUps: [(champion: String, stars: Int)] = []
    public var itemDrops: [(item: String, receiver: String)] = []
    /// My health before the combat, and the board that went into it. nil without a snapshot.
    public var healthBefore: Int?
    public var board: [BoardPiece]?
    /// My health after the combat. nil if unknown.
    public var healthAfter: Int?
    /// nil without screen readings.
    public var screen: RoundScreen?
}

public struct MatchReport: Sendable {
    public var summary: MatchSummary
    public var namesValid: Bool
    public var rounds: [RoundReport]
    /// Events of a match without any phase event.
    public var loose: RoundReport?
    public var meNote: String?
    /// The result of the screen analysis, if there is one.
    public var screenAnalysis: ScreenAnalysisRow?
    /// Picks set by hand in a match whose round names are not valid. They have no round to sit in.
    public var unplacedPicks: [PickRow] = []
}

// MARK: - Screen analysis rows

public struct ScreenAnalysisRow: Equatable, Sendable {
    public var matchId: String
    public var analyzedAt: Int64
    public var readerVersion: Int
    /// `done`, `unsupported` or `no_hud`.
    public var state: String
    public var frames: Int
    public var hudFrames: Int
    public var stageMismatch: Int
    public var verified: Bool
    /// `ended_at` of the match when it was analyzed.
    public var matchEndedAt: Int64
    /// Time of the newest screenshot that the analysis saw.
    public var lastFrameAt: Int64
    /// When the cleanup began. nil before.
    public var cleanedAt: Int64?
    public var namesValid: Bool

    public init(
        matchId: String, analyzedAt: Int64, readerVersion: Int, state: String, frames: Int, hudFrames: Int,
        stageMismatch: Int, verified: Bool, matchEndedAt: Int64 = 0, lastFrameAt: Int64 = 0, cleanedAt: Int64? = nil,
        namesValid: Bool = true
    ) {
        self.matchEndedAt = matchEndedAt
        self.lastFrameAt = lastFrameAt
        self.cleanedAt = cleanedAt
        self.namesValid = namesValid
        self.matchId = matchId
        self.analyzedAt = analyzedAt
        self.readerVersion = readerVersion
        self.state = state
        self.frames = frames
        self.hudFrames = hudFrames
        self.stageMismatch = stageMismatch
        self.verified = verified
    }
}

public struct ReadingRow: Equatable, Sendable {
    public var at: Int64
    /// `gold`, `level`, `xp` or `shop`.
    public var kind: String
    public var value: String
    public init(at: Int64, kind: String, value: String) {
        self.at = at
        self.kind = kind
        self.value = value
    }
}

public struct OfferRow: Equatable, Sendable {
    public var pickNo: Int
    public var at: Int64
    public var slot: Int
    public var name: String
    public init(pickNo: Int, at: Int64, slot: Int, name: String) {
        self.pickNo = pickNo
        self.at = at
        self.slot = slot
        self.name = name
    }
}

public struct PickRow: Equatable, Sendable {
    public var pickNo: Int
    public var name: String?
    /// `auto`, `manual` or `unknown`.
    public var source: String
    public var score: Double?
    public init(pickNo: Int, name: String?, source: String, score: Double?) {
        self.pickNo = pickNo
        self.name = name
        self.source = source
        self.score = score
    }
}

public struct KeyFrameRow: Hashable, Sendable {
    public var at: Int64
    public var reason: String
    public init(at: Int64, reason: String) {
        self.at = at
        self.reason = reason
    }
}

/// A whole analysis result, written in one transaction.
public struct ScreenResult: Sendable {
    public var analysis: ScreenAnalysisRow
    public var readings: [ReadingRow] = []
    public var offers: [OfferRow] = []
    public var picks: [PickRow] = []
    public var keyFrames: [KeyFrameRow] = []

    public init(analysis: ScreenAnalysisRow) {
        self.analysis = analysis
    }
}

// MARK: - Store

/// SQLite wrapper. Not thread-safe: use one instance from one thread.
public final class Store {
    public static let dbFileName = "recorder.sqlite"
    public static let schemaVersion: Int32 = 4
    public static func backupFileName(version: Int32) -> String { "recorder.v\(version).backup.sqlite" }
    public static let backupFileName = backupFileName(version: 1)
    public static let reconnectWaitMs: Int64 = 60 * 60 * 1000

    public let dataDir: URL
    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private var inBatch = false
    private var txOpen = false

    public static func dbPath(in dataDir: URL) -> String {
        dataDir.appendingPathComponent(dbFileName).path
    }

    /// `durable` sets `synchronous=FULL`: a commit survives a power loss. The analyzer needs this, because
    /// screenshots are deleted after its commit.
    public init(dataDir: URL, durable: Bool = false) throws {
        self.dataDir = dataDir
        let fm = FileManager.default
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dataDir.path, 0o700)
        let path = Store.dbPath(in: dataDir)
        if !fm.fileExists(atPath: path) {
            let fd = open(path, O_RDWR | O_CREAT, 0o600)
            if fd >= 0 { close(fd) }
        }
        chmod(path, 0o600)
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK
        else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "열 수 없음"
            sqlite3_close_v2(db)
            db = nil
            throw StoreError(message: "DB를 열 수 없습니다: \(message)")
        }
        sqlite3_busy_timeout(db, 30_000)
        // Two processes may create a new database at the same time. Retry for up to 5 seconds.
        let deadline = Date().addingTimeInterval(5)
        while true {
            do {
                try exec("PRAGMA journal_mode=WAL")
                break
            } catch {
                if Date() > deadline { throw error }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        try exec(durable ? "PRAGMA synchronous=FULL" : "PRAGMA synchronous=NORMAL")
        try exec("PRAGMA foreign_keys=ON")
        try migrate()
    }

    deinit { closeDatabase() }

    public func closeDatabase() {
        for (_, stmt) in statements { sqlite3_finalize(stmt) }
        statements = [:]
        if let db { sqlite3_close_v2(db) }
        db = nil
    }

    private func migrate() throws {
        let opened = try userVersion()
        if opened > Store.schemaVersion {
            throw StoreError(message: "DB 버전(\(opened))이 이 프로그램보다 새롭습니다.")
        }
        if opened == Store.schemaVersion { return }
        // A version 1, 2 or 3 database gets a copy before the upgrade. If the copy fails, no upgrade.
        if (1...3).contains(opened) { try backup(version: opened) }
        try exec("BEGIN IMMEDIATE")
        do {
            var version = try userVersion()
            if version == 0 {
                try exec("""
                CREATE TABLE IF NOT EXISTS match(id TEXT PRIMARY KEY, started_at INTEGER, ended_at INTEGER,
                  end_reason TEXT CHECK(end_reason IN ('left','log_closed')), queue_type TEXT, set_name TEXT);
                CREATE TABLE IF NOT EXISTS event(id INTEGER PRIMARY KEY, match_id TEXT NOT NULL REFERENCES match(id), at INTEGER NOT NULL,
                  kind TEXT NOT NULL CHECK(kind IN ('phase','purchase','star_up','item_drop')),
                  subject TEXT NOT NULL, actor TEXT NOT NULL DEFAULT '', detail TEXT NOT NULL DEFAULT '',
                  source TEXT NOT NULL DEFAULT 'log', UNIQUE(match_id, at, kind, subject, actor, detail));
                CREATE TABLE IF NOT EXISTS board_snapshot(id INTEGER PRIMARY KEY, match_id TEXT NOT NULL REFERENCES match(id), at INTEGER NOT NULL,
                  game_seconds INTEGER, sha256 TEXT NOT NULL, raw_json TEXT NOT NULL, UNIQUE(match_id, sha256));
                PRAGMA user_version=1;
                """)
                version = 1
            }
            if version == 1 {
                try exec("""
                CREATE TABLE screen_analysis(match_id TEXT PRIMARY KEY REFERENCES match(id), analyzed_at INTEGER NOT NULL,
                  reader_version INTEGER NOT NULL, state TEXT NOT NULL CHECK(state IN ('done','unsupported','no_hud')),
                  frames INTEGER NOT NULL, hud_frames INTEGER NOT NULL, stage_mismatch INTEGER NOT NULL, verified INTEGER NOT NULL,
                  match_ended_at INTEGER NOT NULL, last_frame_at INTEGER NOT NULL, cleaned_at INTEGER,
                  names_valid INTEGER NOT NULL);
                CREATE TABLE reading(id INTEGER PRIMARY KEY, match_id TEXT NOT NULL REFERENCES match(id), at INTEGER NOT NULL,
                  kind TEXT NOT NULL CHECK(kind IN ('gold','level','xp','shop')), value TEXT NOT NULL, UNIQUE(match_id, at, kind));
                CREATE TABLE augment_offer(id INTEGER PRIMARY KEY, match_id TEXT NOT NULL REFERENCES match(id), pick_no INTEGER NOT NULL CHECK(pick_no BETWEEN 1 AND 3),
                  at INTEGER NOT NULL, slot INTEGER NOT NULL CHECK(slot BETWEEN 1 AND 3), name TEXT NOT NULL, UNIQUE(match_id, pick_no, at, slot));
                CREATE TABLE augment_pick(match_id TEXT NOT NULL REFERENCES match(id), pick_no INTEGER NOT NULL CHECK(pick_no BETWEEN 1 AND 3),
                  name TEXT, source TEXT NOT NULL CHECK(source IN ('auto','manual','unknown')), score REAL, PRIMARY KEY(match_id, pick_no));
                CREATE TABLE key_frame(match_id TEXT NOT NULL REFERENCES match(id), at INTEGER NOT NULL, reason TEXT NOT NULL, PRIMARY KEY(match_id, at, reason));
                PRAGMA user_version=2;
                """)
                version = 2
            }
            if version == 2 {
                try exec("""
                CREATE TABLE trait_scan(match_id TEXT PRIMARY KEY REFERENCES match(id), analyzed_at INTEGER NOT NULL,
                  trait_version INTEGER NOT NULL);
                CREATE TABLE trait_reading(match_id TEXT NOT NULL REFERENCES match(id), at INTEGER NOT NULL,
                  slot INTEGER NOT NULL CHECK(slot BETWEEN 1 AND 9),
                  tier TEXT NOT NULL CHECK(tier IN ('off','bronze','silver','gold','unique','other','covered')),
                  name TEXT, count INTEGER, PRIMARY KEY(match_id, at, slot));
                PRAGMA user_version=3;
                """)
                version = 3
            }
            if version == 3 {
                try exec("""
                CREATE TABLE placement_scan(match_id TEXT PRIMARY KEY REFERENCES match(id), analyzed_at INTEGER NOT NULL,
                  placement_version INTEGER NOT NULL);
                CREATE TABLE placement(match_id TEXT NOT NULL REFERENCES match(id), at INTEGER NOT NULL,
                  area TEXT NOT NULL CHECK(area IN ('board','bench')), row INTEGER NOT NULL CHECK(row BETWEEN 0 AND 4),
                  col INTEGER NOT NULL CHECK(col BETWEEN 1 AND 9), name TEXT, star INTEGER,
                  PRIMARY KEY(match_id, at, area, row, col));
                PRAGMA user_version=4;
                """)
                version = 4
            }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    /// Copies a database of `version` next to itself with `VACUUM INTO`. An existing copy stays.
    private func backup(version: Int32) throws {
        let target = dataDir.appendingPathComponent(Store.backupFileName(version: version)).path
        if FileManager.default.fileExists(atPath: target) { return }
        let temp = target + ".tmp-\(getpid())"
        unlink(temp)
        defer { unlink(temp) }
        let quoted = temp.replacingOccurrences(of: "'", with: "''")
        do {
            try exec("VACUUM INTO '\(quoted)'")
        } catch {
            throw StoreError(message: "버전 \(version) 백업을 만들 수 없어 DB를 올리지 않았습니다. \(error)")
        }
        guard chmod(temp, 0o600) == 0 else {
            throw StoreError(message: "버전 \(version) 백업의 권한을 정할 수 없어 DB를 올리지 않았습니다.")
        }
        // Do not replace a copy that another process made in the meantime.
        if FileManager.default.fileExists(atPath: target) { return }
        guard rename(temp, target) == 0 else {
            throw StoreError(message: "버전 \(version) 백업을 저장할 수 없어 DB를 올리지 않았습니다.")
        }
    }

    private func userVersion() throws -> Int32 {
        Int32(try rows("PRAGMA user_version") { Int32($0.int(0)) }.first ?? 0)
    }

    // MARK: Low level

    private func errorMessage() -> String {
        db.map { String(cString: sqlite3_errmsg($0)) } ?? "DB가 닫혀 있습니다"
    }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw StoreError(message: "SQLite 오류: \(errorMessage())")
        }
    }

    private func statement(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &stmt, nil) == SQLITE_OK, let stmt
        else { throw StoreError(message: "SQLite 오류: \(errorMessage())") }
        statements[sql] = stmt
        return stmt
    }

    private func bind(_ stmt: OpaquePointer, _ values: [SQLValue]) {
        for (i, value) in values.enumerated() {
            let index = Int32(i + 1)
            switch value {
            case .int(let v): sqlite3_bind_int64(stmt, index, v)
            case .text(let v): sqlite3_bind_text(stmt, index, v, -1, sqliteTransient)
            case .real(let v): sqlite3_bind_double(stmt, index, v)
            case .null: sqlite3_bind_null(stmt, index)
            }
        }
    }

    /// Runs a statement and returns the number of changed rows.
    @discardableResult
    func run(_ sql: String, _ values: [SQLValue] = []) throws -> Int {
        let stmt = try statement(sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bind(stmt, values)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw StoreError(message: "SQLite 오류: \(errorMessage())")
        }
        return Int(sqlite3_changes(db))
    }

    func rows<T>(_ sql: String, _ values: [SQLValue] = [], _ map: (Row) -> T) throws -> [T] {
        let stmt = try statement(sql)
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        bind(stmt, values)
        var result: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                result.append(map(Row(stmt: stmt)))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw StoreError(message: "SQLite 오류: \(errorMessage())")
            }
        }
        return result
    }

    // MARK: Transactions

    /// Groups writes in one transaction. The transaction starts at the first write.
    public func batch<T>(_ body: () throws -> T) throws -> T {
        if inBatch { return try body() }
        inBatch = true
        defer { inBatch = false }
        do {
            let result = try body()
            if txOpen {
                txOpen = false
                do {
                    try exec("COMMIT")
                } catch {
                    try? exec("ROLLBACK")
                    throw error
                }
            }
            return result
        } catch {
            if txOpen {
                txOpen = false
                try? exec("ROLLBACK")
            }
            throw error
        }
    }

    private func beforeWrite() throws {
        if inBatch && !txOpen {
            try exec("BEGIN IMMEDIATE")
            txOpen = true
        }
    }

    // MARK: Writes

    /// Starts a match or continues it after a reconnect.
    /// Keeps the earliest `started_at`. Clears the end only if `at` is later than `ended_at`.
    public func beginMatch(id: String, at: Int64) throws {
        try beforeWrite()
        try run("""
        INSERT INTO match(id, started_at) VALUES(?1, ?2)
        ON CONFLICT(id) DO UPDATE SET started_at = CASE
          WHEN match.started_at IS NULL OR excluded.started_at < match.started_at
          THEN excluded.started_at ELSE match.started_at END
        """, [.text(id), .int(at)])
        try run("""
        UPDATE match SET ended_at = NULL, end_reason = NULL
        WHERE id = ?1 AND ended_at IS NOT NULL AND ended_at < ?2
        """, [.text(id), .int(at)])
    }

    /// Keeps the latest `ended_at`. At the same time `left` replaces `log_closed`.
    public func endMatch(id: String, at: Int64, reason: String) throws {
        try beforeWrite()
        try run("""
        UPDATE match SET ended_at = ?2, end_reason = ?3
        WHERE id = ?1
          AND NOT EXISTS (SELECT 1 FROM event WHERE match_id = ?1 AND at > ?2)
          AND (ended_at IS NULL OR ended_at < ?2
          OR (ended_at = ?2 AND end_reason = 'log_closed' AND ?3 = 'left'))
        """, [.text(id), .int(at), .text(reason)])
    }

    @discardableResult
    public func addEvent(
        matchId: String, at: Int64, kind: String, subject: String, actor: String = "", detail: String = ""
    ) throws -> Bool {
        try beforeWrite()
        let inserted = try run("""
        INSERT OR IGNORE INTO event(match_id, at, kind, subject, actor, detail) VALUES(?1, ?2, ?3, ?4, ?5, ?6)
        """, [.text(matchId), .int(at), .text(kind), .text(subject), .text(actor), .text(detail)]) > 0
        // An event after the end means that the match went on.
        try run("""
        UPDATE match SET ended_at = NULL, end_reason = NULL
        WHERE id = ?1 AND ended_at IS NOT NULL AND ended_at < ?2
        """, [.text(matchId), .int(at)])
        return inserted
    }

    /// Returns true if the snapshot is new.
    public func saveSnapshot(
        matchId: String, at: Int64, gameSeconds: Int64?, sha256: String, rawJSON: String,
        queueType: String?, setName: String?
    ) throws -> Bool {
        try beforeWrite()
        try run("""
        INSERT INTO match(id, queue_type, set_name) VALUES(?1, ?2, ?3)
        ON CONFLICT(id) DO UPDATE SET queue_type = COALESCE(match.queue_type, excluded.queue_type),
          set_name = COALESCE(match.set_name, excluded.set_name)
        """, [.text(matchId), .opt(queueType), .opt(setName)])
        return try run("""
        INSERT OR IGNORE INTO board_snapshot(match_id, at, game_seconds, sha256, raw_json) VALUES(?1, ?2, ?3, ?4, ?5)
        """, [.text(matchId), .int(at), .opt(gameSeconds), .text(sha256), .text(rawJSON)]) > 0
    }

    // MARK: Reads

    public func matchCount() throws -> Int { Int(try rows("SELECT COUNT(*) FROM match") { $0.int(0) }[0]) }
    public func eventCount() throws -> Int { Int(try rows("SELECT COUNT(*) FROM event") { $0.int(0) }[0]) }
    public func snapshotCount() throws -> Int { Int(try rows("SELECT COUNT(*) FROM board_snapshot") { $0.int(0) }[0]) }

    private static let summarySQL = """
    SELECT m.id, m.started_at, m.ended_at, m.end_reason, m.queue_type,
      (SELECT COUNT(*) FROM event e WHERE e.match_id = m.id AND e.kind = 'purchase'),
      (SELECT COUNT(*) FROM board_snapshot s WHERE s.match_id = m.id)
    FROM match m
    """

    /// Fills round and planning counts from the phase marks and snapshot times.
    private func summaries(where clause: String, _ values: [SQLValue], order: String) throws -> [MatchSummary] {
        struct Base { var id: String; var startedAt: Int64?; var endedAt: Int64?; var reason: String?
            var queue: String?; var purchases: Int; var snapshots: Int }
        let bases = try rows(Store.summarySQL + clause + order, values) {
            Base(id: $0.text(0), startedAt: $0.intOrNil(1), endedAt: $0.intOrNil(2), reason: $0.textOrNil(3),
                 queue: $0.textOrNil(4), purchases: Int($0.int(5)), snapshots: Int($0.int(6)))
        }
        if bases.isEmpty { return [] }
        var marks: [String: [PhaseMark]] = [:]
        let phaseRows = try rows(
            "SELECT match_id, at, subject FROM event WHERE kind = 'phase' ORDER BY match_id, at, id"
        ) { ($0.text(0), $0.int(1), $0.text(2)) }
        for (id, at, subject) in phaseRows {
            if let phase = Phase(rawValue: subject) { marks[id, default: []].append(PhaseMark(at: at, phase: phase)) }
        }
        var snaps: [String: [Int64]] = [:]
        let snapRows = try rows("SELECT match_id, at FROM board_snapshot") { ($0.text(0), $0.int(1)) }
        for (id, at) in snapRows {
            snaps[id, default: []].append(at)
        }
        return bases.map { b in
            let timeline = RoundTimeline(marks: marks[b.id] ?? [])
            let times = snaps[b.id] ?? []
            let covered = timeline.planningMarks.filter { p in
                times.contains { abs($0 - p) <= RoundTimeline.snapshotWindowMs }
            }.count
            return MatchSummary(
                id: b.id, startedAt: b.startedAt, endedAt: b.endedAt, endReason: b.reason, queueType: b.queue,
                roundCount: timeline.rounds.count, purchaseCount: b.purchases,
                planningCount: timeline.planningMarks.count, coveredPlanningCount: covered,
                snapshotCount: b.snapshots)
        }
    }

    /// Newest first.
    public func listMatches() throws -> [MatchSummary] {
        try summaries(where: "", [], order: " ORDER BY COALESCE(m.started_at, 0) DESC, m.id DESC")
    }

    public func match(id: String) throws -> MatchSummary? {
        try summaries(where: " WHERE m.id = ?1", [.text(id)], order: "").first
    }

    /// Decides whether `show` may print a match. `now` is epoch ms.
    public func resolveShow(_ argument: String, now: Int64) throws -> ShowTarget {
        func gate(_ m: MatchSummary) -> ShowTarget {
            guard let ended = m.endedAt else { return .notFinished(m.id) }
            if m.endReason == "log_closed", now - ended < Store.reconnectWaitMs {
                return .waitingForReconnect(m.id)
            }
            return .ok(m.id)
        }
        if argument == "last" {
            for m in try listMatches() {
                if case .ok(let id) = gate(m) { return .ok(id) }
            }
            return .noneViewable
        }
        guard let m = try match(id: argument) else { return .notFound }
        return gate(m)
    }

    /// My PUUID: the only one that is in every match that has a snapshot.
    /// Needs snapshots of at least two matches.
    public func findMe() throws -> MeResult {
        let all = try rows("SELECT match_id, raw_json FROM board_snapshot") { ($0.text(0), $0.text(1)) }
        var perMatch: [String: Set<String>] = [:]
        for (matchId, raw) in all {
            guard let parsed = SnapshotParser.parse(Data(raw.utf8)) else { continue }
            perMatch[matchId, default: []].formUnion(parsed.players.map(\.puuid).filter { !$0.isEmpty })
        }
        if perMatch.count < 2 {
            return .unknown("스냅샷이 있는 판이 \(perMatch.count)개라서 내 계정을 알 수 없습니다 (2개 이상 필요)")
        }
        var common: Set<String>?
        for set in perMatch.values { common = common.map { $0.intersection(set) } ?? set }
        let found = common ?? []
        if found.count == 1, let one = found.first { return .found(one) }
        if found.isEmpty { return .unknown("모든 판에 공통인 계정이 없어서 내 계정을 알 수 없습니다") }
        return .unknown("모든 판에 공통인 계정이 \(found.count)개라서 내 계정을 알 수 없습니다")
    }

    /// Builds the per-round report of a match. `mePUUID` nil leaves out boards.
    public func matchReport(id: String, mePUUID: String?, meNote: String? = nil) throws -> MatchReport? {
        guard let summary = try match(id: id) else { return nil }
        struct Ev { var at: Int64; var kind: String; var subject: String; var detail: String }
        let events = try rows(
            "SELECT at, kind, subject, detail FROM event WHERE match_id = ?1 ORDER BY at, id", [.text(id)]
        ) { Ev(at: $0.int(0), kind: $0.text(1), subject: $0.text(2), detail: $0.text(3)) }

        let marks = events.filter { $0.kind == "phase" }.compactMap { e in
            Phase(rawValue: e.subject).map { PhaseMark(at: e.at, phase: $0) }
        }
        let timeline = RoundTimeline(marks: marks)

        var reports: [Int: RoundReport] = [:]
        func report(_ ordinal: Int) -> RoundReport {
            reports[ordinal] ?? RoundReport(
                ordinal: ordinal, label: timeline.label(ordinal: ordinal),
                kind: timeline.rounds.first(where: { $0.ordinal == ordinal })?.kind)
        }
        for round in timeline.rounds { reports[round.ordinal] = report(round.ordinal) }

        var loose = RoundReport(ordinal: 0, label: "라운드 없음", kind: nil)
        var hasLoose = false
        for e in events where e.kind != "phase" {
            if let ordinal = timeline.ordinal(forEventAt: e.at) {
                var r = report(ordinal)
                Store.add(e.kind, e.subject, e.detail, to: &r)
                reports[ordinal] = r
            } else {
                Store.add(e.kind, e.subject, e.detail, to: &loose)
                hasLoose = true
            }
        }

        if let me = mePUUID, !me.isEmpty {
            let snaps = try rows(
                "SELECT at, raw_json FROM board_snapshot WHERE match_id = ?1 ORDER BY at, id", [.text(id)]
            ) { ($0.int(0), $0.text(1)) }.compactMap { (at, raw) -> (at: Int64, mine: SnapshotPlayer?)? in
                guard let parsed = SnapshotParser.parse(Data(raw.utf8)) else { return nil }
                return (at, parsed.players.first { $0.puuid == me })
            }
            // Board and health before the combat: the snapshot nearest to the `planning` mark, within 2 s.
            let combats = timeline.rounds.filter { $0.kind == .combat }
            for round in combats {
                guard let planningAt = round.planningAt else { continue }
                let near = snaps.filter { abs($0.at - planningAt) <= RoundTimeline.snapshotWindowMs }
                guard let best = near.min(by: { abs($0.at - planningAt) < abs($1.at - planningAt) }),
                      let mine = best.mine
                else { continue }
                var r = report(round.ordinal)
                r.healthBefore = mine.health
                r.board = mine.board
                reports[round.ordinal] = r
            }
            // Health after the combat: the next combat round's health before it.
            for (index, round) in combats.enumerated() {
                var after: Int?
                if index + 1 < combats.count {
                    after = reports[combats[index + 1].ordinal]?.healthBefore
                } else if let planningAt = round.planningAt {
                    after = snaps.last { $0.at > planningAt + RoundTimeline.snapshotWindowMs }?.mine?.health
                }
                var r = report(round.ordinal)
                r.healthAfter = after
                reports[round.ordinal] = r
            }
        }

        let analysis = try screenAnalysis(matchId: id)
        try applyScreen(
            matchId: id, timeline: timeline, readings: analysis?.state == "done", reports: &reports)

        return MatchReport(
            summary: summary, namesValid: timeline.namesValid,
            rounds: reports.keys.sorted().map { reports[$0]! },
            loose: hasLoose ? loose : nil, meNote: meNote, screenAnalysis: analysis,
            unplacedPicks: try picks(matchId: id).filter { p in
                !reports.values.contains { $0.screen?.pick?.pickNo == p.pickNo }
            })
    }

    /// Adds gold, level, shop and augment lines to the rounds.
    /// A start value is the first reading in the round. An end value is the last one in it.
    /// Without readings only the picks are added, so that a pick set by hand shows.
    private func applyScreen(
        matchId: String, timeline: RoundTimeline, readings withReadings: Bool, reports: inout [Int: RoundReport]
    ) throws {
        struct Placed { var ordinal: Int; var value: String }
        var series: [String: [Placed]] = [:]
        for r in withReadings ? try readings(matchId: matchId) : [] {
            guard let ordinal = timeline.ordinal(forEventAt: r.at) else { continue }
            series[r.kind, default: []].append(Placed(ordinal: ordinal, value: r.value))
        }
        // Shops that brought a card the previous shop did not have.
        var newShops: [Int: Int] = [:]
        var previous: [String?]?
        for shop in series["shop"] ?? [] {
            guard let data = shop.value.data(using: .utf8),
                  let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any], array.count == 5
            else { continue }
            let names = array.map { $0 as? String }
            let fresh = names.indices.contains { i in
                guard let name = names[i], !name.isEmpty else { return false }
                guard let last = previous else { return true }
                // An unread card before is not a reason to count a new shop.
                guard let before = last[i] else { return false }
                return before != name
            }
            if fresh { newShops[shop.ordinal, default: 0] += 1 }
            previous = names
        }
        // The traits and units of a round are those of its last `planning` key frame. No rows there: no lines.
        var traitsByRound: [Int: [TraitRow]] = [:]
        var placementByRound: [Int: [PlacementRow]] = [:]
        if withReadings {
            var lastPlanning: [Int: Int64] = [:]
            for k in try keyFrames(matchId: matchId) where k.reason == "planning" {
                guard let ordinal = timeline.ordinal(forEventAt: k.at) else { continue }
                lastPlanning[ordinal] = max(lastPlanning[ordinal] ?? k.at, k.at)
            }
            for t in try traits(matchId: matchId) {
                guard let ordinal = timeline.ordinal(forEventAt: t.at), lastPlanning[ordinal] == t.at else { continue }
                traitsByRound[ordinal, default: []].append(t.row)
            }
            for p in try placements(matchId: matchId) {
                guard let ordinal = timeline.ordinal(forEventAt: p.at), lastPlanning[ordinal] == p.at else { continue }
                placementByRound[ordinal, default: []].append(p.row)
            }
        }
        let offerRows = withReadings ? try offers(matchId: matchId) : []
        let pickRows = try picks(matchId: matchId)

        // Only readings inside the round count. Nothing is carried over from an earlier round.
        func span(_ kind: String, _ ordinal: Int) -> (start: Int?, end: Int?) {
            let inside = (series[kind] ?? []).filter { $0.ordinal == ordinal }
            return (inside.first.flatMap { Int($0.value) }, inside.last.flatMap { Int($0.value) })
        }

        for ordinal in reports.keys.sorted() {
            var screen = RoundScreen()
            let gold = span("gold", ordinal), level = span("level", ordinal)
            screen.goldStart = gold.start
            screen.goldEnd = gold.end
            screen.levelStart = level.start
            screen.levelEnd = level.end
            screen.newShops = newShops[ordinal] ?? 0
            screen.traits = traitsByRound[ordinal] ?? []
            screen.placement = placementByRound[ordinal] ?? []
            if timeline.namesValid, let index = AugmentRounds.ordinals.firstIndex(of: ordinal) {
                let pickNo = index + 1
                screen.pickNo = pickNo
                var sets: [Int64: [Int: String]] = [:]
                for o in offerRows where o.pickNo == pickNo { sets[o.at, default: [:]][o.slot] = o.name }
                screen.offers = sets.keys.sorted().map { at in
                    (1...3).map { sets[at]?[$0] ?? "?" }
                }
                screen.pick = pickRows.first { $0.pickNo == pickNo }
            }
            var report = reports[ordinal]!
            if withReadings || screen.pick != nil {
                report.screen = screen
                reports[ordinal] = report
            }
        }
    }

    private static func add(_ kind: String, _ subject: String, _ detail: String, to r: inout RoundReport) {
        switch kind {
        case "purchase":
            if let i = r.purchases.firstIndex(where: { $0.champion == subject }) {
                r.purchases[i].count += 1
            } else {
                r.purchases.append((subject, 1))
            }
        case "star_up": r.starUps.append((subject, Int(detail) ?? 0))
        case "item_drop": r.itemDrops.append((subject, detail))
        default: break
        }
    }
}

// MARK: - Screen analysis (schema 2)

/// Pick numbers of the three augment rounds: 2-1, 3-2 and 4-2.
public enum AugmentRounds {
    /// Draft/combat ordinals of the augment rounds.
    public static let ordinals = [5, 13, 20]
    public static let names = ["2-1", "3-2", "4-2"]

    public static func pickNo(roundName: String) -> Int? {
        names.firstIndex(of: roundName).map { $0 + 1 }
    }
}

extension Store {
    /// Number of draft/combat marks of a match, and its last phase mark. Used for the live state.
    public func phaseSummary(matchId: String) throws -> (roundMarks: Int, last: Phase?) {
        let subjects = try rows(
            "SELECT subject FROM event WHERE match_id = ?1 AND kind = 'phase' ORDER BY at, id", [.text(matchId)]
        ) { $0.text(0) }
        let phases = subjects.compactMap { Phase(rawValue: $0) }
        return (phases.filter { $0 != .planning }.count, phases.last)
    }

    public func screenAnalysis(matchId: String) throws -> ScreenAnalysisRow? {
        try rows(
            """
            SELECT match_id, analyzed_at, reader_version, state, frames, hud_frames, stage_mismatch, verified,
              match_ended_at, last_frame_at, cleaned_at, names_valid
            FROM screen_analysis WHERE match_id = ?1
            """, [.text(matchId)]
        ) {
            ScreenAnalysisRow(
                matchId: $0.text(0), analyzedAt: $0.int(1), readerVersion: Int($0.int(2)), state: $0.text(3),
                frames: Int($0.int(4)), hudFrames: Int($0.int(5)), stageMismatch: Int($0.int(6)),
                verified: $0.int(7) != 0, matchEndedAt: $0.int(8), lastFrameAt: $0.int(9), cleanedAt: $0.intOrNil(10),
                namesValid: $0.int(11) != 0)
        }.first
    }

    /// The analysis row if every condition for the cleanup that the database can check holds:
    /// state `done`, valid names, the match ended at least 60 minutes ago, and it ended
    /// at the time that the analysis saw.
    public func cleanupCandidate(matchId: String, now: Int64) throws -> ScreenAnalysisRow? {
        guard let row = try screenAnalysis(matchId: matchId), row.state == "done", row.namesValid,
              let ended = try rows("SELECT ended_at FROM match WHERE id = ?1", [.text(matchId)], { $0.intOrNil(0) }).first ?? nil,
              ended == row.matchEndedAt, now - ended >= Store.reconnectWaitMs
        else { return nil }
        return row
    }

    /// Commits the start of a cleanup.
    public func markCleaned(matchId: String, at: Int64) throws {
        try batch {
            try beforeWrite()
            try run("UPDATE screen_analysis SET cleaned_at = ?2 WHERE match_id = ?1 AND cleaned_at IS NULL", [.text(matchId), .int(at)])
        }
    }

    /// Matches with a screen analysis that may still need a cleanup.
    public func cleanupPending() throws -> [String] {
        try rows("SELECT match_id FROM screen_analysis WHERE state = 'done' AND names_valid = 1") { $0.text(0) }
    }

    /// State of the screen analysis per match id.
    public func screenStates() throws -> [String: String] {
        Dictionary(
            uniqueKeysWithValues: try rows("SELECT match_id, state FROM screen_analysis") { ($0.text(0), $0.text(1)) })
    }

    public func readings(matchId: String) throws -> [ReadingRow] {
        try rows("SELECT at, kind, value FROM reading WHERE match_id = ?1 ORDER BY at, id", [.text(matchId)]) {
            ReadingRow(at: $0.int(0), kind: $0.text(1), value: $0.text(2))
        }
    }

    public func offers(matchId: String) throws -> [OfferRow] {
        try rows(
            "SELECT pick_no, at, slot, name FROM augment_offer WHERE match_id = ?1 ORDER BY pick_no, at, slot",
            [.text(matchId)]
        ) { OfferRow(pickNo: Int($0.int(0)), at: $0.int(1), slot: Int($0.int(2)), name: $0.text(3)) }
    }

    public func picks(matchId: String) throws -> [PickRow] {
        try rows(
            "SELECT pick_no, name, source, score FROM augment_pick WHERE match_id = ?1 ORDER BY pick_no",
            [.text(matchId)]
        ) {
            PickRow(
                pickNo: Int($0.int(0)), name: $0.textOrNil(1), source: $0.text(2),
                score: sqlite3_column_type($0.stmt, 3) == SQLITE_NULL ? nil : sqlite3_column_double($0.stmt, 3))
        }
    }

    public func keyFrames(matchId: String) throws -> [KeyFrameRow] {
        try rows("SELECT at, reason FROM key_frame WHERE match_id = ?1 ORDER BY at, reason", [.text(matchId)]) {
            KeyFrameRow(at: $0.int(0), reason: $0.text(1))
        }
    }

    /// Replaces the earlier automatic result of a match in one transaction.
    /// A pick that the user set by hand stays, and no automatic pick replaces it.
    public func writeScreenResult(_ result: ScreenResult) throws {
        try batch {
            try beforeWrite()
            let id = result.analysis.matchId
            let key = [SQLValue.text(id)]
            // A match whose cleanup began cannot be analyzed again: the originals are going.
            if try screenAnalysis(matchId: id)?.cleanedAt != nil {
                throw StoreError(message: "이미 화면을 정리한 판입니다")
            }
            try run("DELETE FROM reading WHERE match_id = ?1", key)
            try run("DELETE FROM augment_offer WHERE match_id = ?1", key)
            try run("DELETE FROM key_frame WHERE match_id = ?1", key)
            try run("DELETE FROM trait_reading WHERE match_id = ?1", key)
            try run("DELETE FROM trait_scan WHERE match_id = ?1", key)
            try run("DELETE FROM placement WHERE match_id = ?1", key)
            try run("DELETE FROM placement_scan WHERE match_id = ?1", key)
            try run("DELETE FROM augment_pick WHERE match_id = ?1 AND source != 'manual'", key)
            let a = result.analysis
            try run(
                """
                INSERT OR REPLACE INTO screen_analysis(match_id, analyzed_at, reader_version, state, frames, hud_frames,
                  stage_mismatch, verified, match_ended_at, last_frame_at, cleaned_at, names_valid)
                VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
                """,
                [.text(id), .int(a.analyzedAt), .int(Int64(a.readerVersion)), .text(a.state), .int(Int64(a.frames)),
                 .int(Int64(a.hudFrames)), .int(Int64(a.stageMismatch)), .int(a.verified ? 1 : 0),
                 .int(a.matchEndedAt), .int(a.lastFrameAt), .opt(a.cleanedAt), .int(a.namesValid ? 1 : 0)])
            // Plain inserts: a row that breaks a constraint fails the whole transaction.
            var seenReadings = Set<String>()
            for r in result.readings where seenReadings.insert("\(r.at)/\(r.kind)").inserted {
                try run(
                    "INSERT INTO reading(match_id, at, kind, value) VALUES(?1, ?2, ?3, ?4)",
                    [.text(id), .int(r.at), .text(r.kind), .text(r.value)])
            }
            for o in result.offers {
                try run(
                    "INSERT INTO augment_offer(match_id, pick_no, at, slot, name) VALUES(?1, ?2, ?3, ?4, ?5)",
                    [.text(id), .int(Int64(o.pickNo)), .int(o.at), .int(Int64(o.slot)), .text(o.name)])
            }
            // Only manual picks are left now. No automatic pick takes their place.
            let manual = Set(try rows("SELECT pick_no FROM augment_pick WHERE match_id = ?1", key) { Int($0.int(0)) })
            for p in result.picks where !manual.contains(p.pickNo) {
                try run(
                    "INSERT INTO augment_pick(match_id, pick_no, name, source, score) VALUES(?1, ?2, ?3, ?4, ?5)",
                    [.text(id), .int(Int64(p.pickNo)), .opt(p.name), .text(p.source), SQLValue.realText(p.score)])
            }
            for k in Set(result.keyFrames) {
                try run(
                    "INSERT INTO key_frame(match_id, at, reason) VALUES(?1, ?2, ?3)",
                    [.text(id), .int(k.at), .text(k.reason)])
            }
        }
    }

    /// Sets the pick of an augment round by hand. Replaces an automatic result.
    public func setManualPick(matchId: String, pickNo: Int, name: String) throws {
        try batch {
            try beforeWrite()
            try run(
                """
                INSERT INTO augment_pick(match_id, pick_no, name, source, score) VALUES(?1, ?2, ?3, 'manual', NULL)
                ON CONFLICT(match_id, pick_no) DO UPDATE SET name = excluded.name, source = 'manual', score = NULL
                """, [.text(matchId), .int(Int64(pickNo)), .text(name)])
        }
    }
}

extension Store {
    /// The phase marks of a match in time order.
    public func phaseMarks(matchId: String) throws -> [PhaseMark] {
        try rows(
            "SELECT at, subject FROM event WHERE match_id = ?1 AND kind = 'phase' ORDER BY at, id", [.text(matchId)]
        ) { ($0.int(0), $0.text(1)) }.compactMap { at, subject in
            Phase(rawValue: subject).map { PhaseMark(at: at, phase: $0) }
        }
    }
}

// MARK: - Traits (schema 3)

extension Store {
    /// Matches with a finished analysis whose trait scan is missing or stale. Oldest first.
    public func traitsPending() throws -> [String] {
        try rows(
            """
            SELECT a.match_id FROM screen_analysis a JOIN match m ON m.id = a.match_id
            LEFT JOIN trait_scan t ON t.match_id = a.match_id AND t.analyzed_at = a.analyzed_at
              AND t.trait_version = ?1
            WHERE a.state = 'done' AND t.match_id IS NULL
            ORDER BY COALESCE(m.started_at, 0), m.id
            """, [.int(Int64(TraitRules.version))]
        ) { $0.text(0) }
    }

    /// Replaces the trait rows of a match in one transaction. Writes nothing and returns false if the
    /// analysis is not the one with `analyzedAt` any more.
    @discardableResult
    public func writeTraits(
        matchId: String, analyzedAt: Int64, version: Int, rows items: [(at: Int64, row: TraitRow)]
    ) throws -> Bool {
        try batch {
            try beforeWrite()
            guard try screenAnalysis(matchId: matchId)?.analyzedAt == analyzedAt else { return false }
            let key = [SQLValue.text(matchId)]
            try run("DELETE FROM trait_reading WHERE match_id = ?1", key)
            try run("DELETE FROM trait_scan WHERE match_id = ?1", key)
            try run(
                "INSERT INTO trait_scan(match_id, analyzed_at, trait_version) VALUES(?1, ?2, ?3)",
                [.text(matchId), .int(analyzedAt), .int(Int64(version))])
            for item in items {
                try run(
                    "INSERT INTO trait_reading(match_id, at, slot, tier, name, count) VALUES(?1, ?2, ?3, ?4, ?5, ?6)",
                    [.text(matchId), .int(item.at), .int(Int64(item.row.slot)), .text(item.row.tier.rawValue),
                     .opt(item.row.name), .opt(item.row.count.map { Int64($0) })])
            }
            return true
        }
    }

    /// The trait rows of a match, only if their scan belongs to the current analysis.
    public func traits(matchId: String) throws -> [(at: Int64, row: TraitRow)] {
        try rows(
            """
            SELECT r.at, r.slot, r.tier, r.name, r.count FROM trait_reading r
            JOIN trait_scan t ON t.match_id = r.match_id
            JOIN screen_analysis a ON a.match_id = r.match_id AND a.analyzed_at = t.analyzed_at
            WHERE r.match_id = ?1 ORDER BY r.at, r.slot
            """,
            [.text(matchId)]
        ) {
            (at: $0.int(0), row: TraitRow(
                slot: Int($0.int(1)), tier: TraitTier(rawValue: $0.text(2)) ?? .covered, name: $0.textOrNil(3),
                count: $0.intOrNil(4).map { Int($0) }))
        }
    }
}

// MARK: - Placement (schema 4)

/// Removes the `DA_` prefix, a leading `<digits>_` and the trailing set number. Used for display only.
public func displayName(_ raw: String) -> String {
    var t = raw
    if t.hasPrefix("DA_") { t.removeFirst(3) }
    let digits = t.prefix { $0.isASCII && $0.isNumber }
    if !digits.isEmpty, t.dropFirst(digits.count).first == "_" { t.removeFirst(digits.count + 1) }
    while let last = t.last, last.isASCII, last.isNumber { t.removeLast() }
    return t.isEmpty ? raw : t
}

extension Store {
    /// Matches with a finished analysis whose placement scan is missing or stale. Oldest first.
    public func placementPending() throws -> [String] {
        try rows(
            """
            SELECT a.match_id FROM screen_analysis a JOIN match m ON m.id = a.match_id
            LEFT JOIN placement_scan t ON t.match_id = a.match_id AND t.analyzed_at = a.analyzed_at
              AND t.placement_version = ?1
            WHERE a.state = 'done' AND t.match_id IS NULL
            ORDER BY COALESCE(m.started_at, 0), m.id
            """, [.int(Int64(BoardRules.version))]
        ) { $0.text(0) }
    }

    /// Replaces the placement rows of a match in one transaction. Writes nothing and returns false if the
    /// analysis is not the one with `analyzedAt` any more.
    @discardableResult
    public func writePlacement(
        matchId: String, analyzedAt: Int64, version: Int, rows items: [(at: Int64, row: PlacementRow)]
    ) throws -> Bool {
        try batch {
            try beforeWrite()
            guard try screenAnalysis(matchId: matchId)?.analyzedAt == analyzedAt else { return false }
            let key = [SQLValue.text(matchId)]
            try run("DELETE FROM placement WHERE match_id = ?1", key)
            try run("DELETE FROM placement_scan WHERE match_id = ?1", key)
            try run(
                "INSERT INTO placement_scan(match_id, analyzed_at, placement_version) VALUES(?1, ?2, ?3)",
                [.text(matchId), .int(analyzedAt), .int(Int64(version))])
            for item in items {
                try run(
                    "INSERT INTO placement(match_id, at, area, row, col, name, star) VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                    [.text(matchId), .int(item.at), .text(item.row.area.rawValue), .int(Int64(item.row.row)),
                     .int(Int64(item.row.col)), .opt(item.row.name), .opt(item.row.star.map { Int64($0) })])
            }
            return true
        }
    }

    /// The placement rows of a match, only if their scan belongs to the current analysis.
    public func placements(matchId: String) throws -> [(at: Int64, row: PlacementRow)] {
        try rows(
            """
            SELECT r.at, r.area, r.row, r.col, r.name, r.star FROM placement r
            JOIN placement_scan t ON t.match_id = r.match_id
            JOIN screen_analysis a ON a.match_id = r.match_id AND a.analyzed_at = t.analyzed_at
            WHERE r.match_id = ?1 ORDER BY r.at, r.area, r.row, r.col
            """,
            [.text(matchId)]
        ) {
            (at: $0.int(0), row: PlacementRow(
                area: PlacementArea(rawValue: $0.text(1)) ?? .board, row: Int($0.int(2)), col: Int($0.int(3)),
                name: $0.textOrNil(4), star: $0.intOrNil(5).map { Int($0) }))
        }
    }

    /// My board in the snapshot nearest to the `planning` mark of each combat round, within the snapshot
    /// window (the rule of `matchReport`). Keyed by the time of the mark. A mark without such a snapshot
    /// is left out.
    public func planningBoards(matchId: String, mePUUID: String) throws -> [Int64: [BoardPiece]] {
        let timeline = RoundTimeline(marks: try phaseMarks(matchId: matchId))
        let snaps = try rows(
            "SELECT at, raw_json FROM board_snapshot WHERE match_id = ?1 ORDER BY at, id", [.text(matchId)]
        ) { ($0.int(0), $0.text(1)) }.compactMap { (at, raw) -> (at: Int64, mine: SnapshotPlayer?)? in
            guard let parsed = SnapshotParser.parse(Data(raw.utf8)) else { return nil }
            return (at, parsed.players.first { $0.puuid == mePUUID })
        }
        var boards: [Int64: [BoardPiece]] = [:]
        for round in timeline.rounds where round.kind == .combat {
            guard let planningAt = round.planningAt else { continue }
            let near = snaps.filter { abs($0.at - planningAt) <= RoundTimeline.snapshotWindowMs }
            guard let best = near.min(by: { abs($0.at - planningAt) < abs($1.at - planningAt) }),
                  let mine = best.mine
            else { continue }
            boards[planningAt] = mine.board
        }
        return boards
    }
}
