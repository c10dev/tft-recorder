import Foundation

public enum TrackerNotice: Equatable, Sendable {
    case matchStarted(id: String)
    case matchEnded(id: String, reason: String)
    case snapshotSaved(matchId: String)
}

/// Assigns log events to matches and writes them to the store.
/// All writes are idempotent. Errors are kept in `error`; call `throwIfFailed()`.
public final class MatchTracker {
    public let store: Store
    public var onNotice: ((TrackerNotice) -> Void)?
    public private(set) var error: Error?
    /// Distinct match ids that started in this tracker, in order.
    public private(set) var startedMatches: [String] = []

    private var gameId: Int64?
    private var gameIdIsAuthoritative = false
    private var open: (id: String, lastEventAt: Int64)?

    public init(store: Store) {
        self.store = store
    }

    public func throwIfFailed() throws {
        if let error { throw error }
    }

    public func handle(_ event: LogEvent) {
        guard error == nil else { return }
        do {
            try apply(event)
        } catch {
            self.error = error
        }
    }

    /// The log file closed. An open match ends with reason `log_closed`.
    public func logClosed() {
        guard error == nil else { return }
        do {
            try closeOpenMatch()
            clearGameId()
        } catch {
            self.error = error
        }
    }

    /// Saves a snapshot. Creates the match row if the log has not shown it yet.
    @discardableResult
    public func handle(snapshot file: SnapshotFile) -> Bool {
        guard error == nil else { return false }
        do {
            let matchId = String(file.parsed.gameId)
            let inserted = try store.saveSnapshot(
                matchId: matchId, at: file.mtimeMs, gameSeconds: file.parsed.gameSeconds,
                sha256: file.sha256, rawJSON: file.rawJSON,
                queueType: file.parsed.queueType, setName: file.parsed.setName)
            if inserted { onNotice?(.snapshotSaved(matchId: matchId)) }
            return inserted
        } catch {
            self.error = error
            return false
        }
    }

    private func apply(_ event: LogEvent) throws {
        switch event {
        case .gameId(let id, let authoritative):
            // A credentials line beats other lines until the match starts.
            // It also counts during a match: the next start can arrive without an end line.
            // A normal end clears the value.
            if authoritative || (open == nil && !gameIdIsAuthoritative) {
                gameId = id
                gameIdIsAuthoritative = authoritative
            }
        case .gameplayStarted(let date):
            let at = Self.ms(date)
            if open != nil { try closeOpenMatch() }
            let id = gameId.map { String($0) } ?? "log-\(at)"
            try store.beginMatch(id: id, at: at)
            open = (id, at)
            if !startedMatches.contains(id) { startedMatches.append(id) }
            onNotice?(.matchStarted(id: id))
        case .gameplayEnded(let date):
            if let current = open {
                try store.endMatch(id: current.id, at: Self.ms(date), reason: "left")
                open = nil
                onNotice?(.matchEnded(id: current.id, reason: "left"))
            }
            clearGameId()
        case .phase(let phase, let date):
            try record(at: Self.ms(date), kind: "phase", subject: phase.rawValue)
        case .purchase(let champion, let actor, let date):
            try record(at: Self.ms(date), kind: "purchase", subject: champion, actor: actor)
        case .starUp(let champion, let actor, let stars, let date):
            try record(at: Self.ms(date), kind: "star_up", subject: champion, actor: actor, detail: String(stars))
        case .itemDrop(let item, let itemActor, let receiver, let date):
            try record(at: Self.ms(date), kind: "item_drop", subject: item, actor: itemActor, detail: receiver)
        }
    }

    private func clearGameId() {
        gameId = nil
        gameIdIsAuthoritative = false
    }

    private func record(at: Int64, kind: String, subject: String, actor: String = "", detail: String = "") throws {
        guard let current = open else { return }  // Events outside a match are dropped.
        try store.addEvent(matchId: current.id, at: at, kind: kind, subject: subject, actor: actor, detail: detail)
        if at > current.lastEventAt { open = (current.id, at) }
    }

    private func closeOpenMatch() throws {
        guard let current = open else { return }
        try store.endMatch(id: current.id, at: current.lastEventAt, reason: "log_closed")
        open = nil
        onNotice?(.matchEnded(id: current.id, reason: "log_closed"))
    }

    private static func ms(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}

/// Reads whole log files into the store. `import` and the start of `watch` use it.
public enum LogImporter {
    /// `TFT-backup-*.log` files of a folder, sorted by name.
    public static func backupFiles(in dir: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names
            .filter { $0.hasPrefix("TFT-backup-") && $0.hasSuffix(".log") }
            .sorted()
            .map { dir.appendingPathComponent($0) }
    }

    /// Reads one file in one transaction. Rolls back and throws if the file cannot be read.
    /// Returns the ids of the matches that started in the file.
    public static func importFile(_ file: URL, into store: Store) throws -> [String] {
        try store.batch {
            let tracker = MatchTracker(store: store)
            let ok = LogTailer.readFile(at: file.path) { line in
                if let event = LogParser.parse(line) { tracker.handle(event) }
            }
            if !ok { throw StoreError(message: "파일을 읽을 수 없습니다") }
            tracker.logClosed()
            try tracker.throwIfFailed()
            return tracker.startedMatches
        }
    }

    /// Reads all backup logs. A failing file is reported in `failures` and the rest go on.
    public static func importBackups(in dir: URL, into store: Store) -> (matches: Set<String>, failures: [String]) {
        var matches = Set<String>()
        var failures: [String] = []
        for file in backupFiles(in: dir) {
            do {
                matches.formUnion(try importFile(file, into: store))
            } catch {
                failures.append("\(file.lastPathComponent): \(error)")
            }
        }
        return (matches, failures)
    }
}
