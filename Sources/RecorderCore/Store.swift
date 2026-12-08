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
    case null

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
}

public struct MatchReport: Sendable {
    public var summary: MatchSummary
    public var namesValid: Bool
    public var rounds: [RoundReport]
    /// Events of a match without any phase event.
    public var loose: RoundReport?
    public var meNote: String?
}

// MARK: - Store

/// SQLite wrapper. Not thread-safe: use one instance from one thread.
public final class Store {
    public static let dbFileName = "recorder.sqlite"
    public static let schemaVersion: Int32 = 1
    public static let reconnectWaitMs: Int64 = 60 * 60 * 1000

    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private var inBatch = false
    private var txOpen = false

    public static func dbPath(in dataDir: URL) -> String {
        dataDir.appendingPathComponent(dbFileName).path
    }

    public init(dataDir: URL) throws {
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
        try exec("PRAGMA synchronous=NORMAL")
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
        var version = try userVersion()
        if version > Store.schemaVersion {
            throw StoreError(message: "DB 버전(\(version))이 이 프로그램보다 새롭습니다.")
        }
        if version == Store.schemaVersion { return }
        try exec("BEGIN IMMEDIATE")
        do {
            version = try userVersion()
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
            }
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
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

        return MatchReport(
            summary: summary, namesValid: timeline.namesValid,
            rounds: reports.keys.sorted().map { reports[$0]! },
            loose: hasLoose ? loose : nil, meNote: meNote)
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
