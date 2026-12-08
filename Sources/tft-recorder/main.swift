import Foundation
import RecorderCore

// MARK: - Output helpers

func out(_ text: String) {
    print(text)
}

func err(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

let usageText = """
사용법: tft-recorder <명령> [옵션]

명령:
  watch              로그와 스냅샷을 추적해 판마다 DB에 저장한다
  import [파일...]    로그 파일을 읽어 저장한다 (인자가 없으면 TFT-backup-*.log 전체)
  list               저장된 판 목록을 최근 순으로 보여 준다
  show <id|last>     끝난 판을 라운드별로 보여 준다

공통 옵션:
  --data-dir <경로>   데이터 폴더 (기본: ~/Library/Application Support/TFTRecorder)
  --log-dir <경로>    로그 폴더 (기본: ~/Library/Logs/TFT)
"""

// MARK: - Options

struct Options {
    var dataDir: URL
    var logDir: URL
    var positional: [String] = []
}

func expand(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
}

/// Returns nil for a bad argument list.
func parseOptions(_ args: [String]) -> Options? {
    var options = Options(
        dataDir: expand("~/Library/Application Support/TFTRecorder"),
        logDir: expand("~/Library/Logs/TFT"))
    var i = 0
    while i < args.count {
        let arg = args[i]
        func value(for name: String) -> String?? {
            if arg == name {
                if i + 1 < args.count { i += 1; return .some(args[i]) }
                return .some(nil)
            }
            if arg.hasPrefix(name + "=") { return .some(String(arg.dropFirst(name.count + 1))) }
            return nil
        }
        if let v = value(for: "--data-dir") {
            guard let v, !v.isEmpty else { return nil }
            options.dataDir = expand(v)
        } else if let v = value(for: "--log-dir") {
            guard let v, !v.isEmpty else { return nil }
            options.logDir = expand(v)
        } else if arg.hasPrefix("-") && arg != "-" {
            return nil
        } else {
            options.positional.append(arg)
        }
        i += 1
    }
    return options
}

// MARK: - Formatting

func displayWidth(_ s: String) -> Int {
    s.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x1100 ? 2 : 1) }
}

func pad(_ s: String, _ width: Int) -> String {
    s + String(repeating: " ", count: max(0, width - displayWidth(s)))
}

func localTime(_ ms: Int64?) -> String {
    guard let ms else { return "-" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = .current
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
}

func duration(_ s: MatchSummary) -> String {
    guard let a = s.startedAt, let b = s.endedAt, b >= a else { return "-" }
    let seconds = (b - a) / 1000
    return "\(seconds / 60)분 \(seconds % 60)초"
}

/// Removes the `DA_` prefix and the trailing set number. Used for display only.
func displayName(_ raw: String) -> String {
    var t = raw
    if t.hasPrefix("DA_") { t.removeFirst(3) }
    while let last = t.last, last.isASCII, last.isNumber { t.removeLast() }
    return t.isEmpty ? raw : t
}

// MARK: - Store access

func openExistingStore(_ o: Options) throws -> Store? {
    guard FileManager.default.fileExists(atPath: Store.dbPath(in: o.dataDir)) else { return nil }
    return try Store(dataDir: o.dataDir)
}

// MARK: - watch

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

func noticeText(_ notice: TrackerNotice) -> String {
    switch notice {
    case .matchStarted(let id): return "판 시작: \(id)"
    case .matchEnded(let id, let reason): return "판 끝: \(id) (\(reason == "left" ? "끝남" : "기록 끊김"))"
    case .snapshotSaved(let id): return "스냅샷 저장: 판 \(id)"
    }
}

func runWatch(_ o: Options) -> Int32 {
    do {
        try FileManager.default.createDirectory(
            at: o.dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(o.dataDir.path, 0o700)
    } catch {
        err("데이터 폴더를 만들 수 없습니다: \(error.localizedDescription)")
        return 1
    }
    let lockFd = open(o.dataDir.appendingPathComponent("watch.lock").path, O_RDWR | O_CREAT, 0o600)
    if lockFd < 0 || flock(lockFd, LOCK_EX | LOCK_NB) != 0 {
        err("같은 데이터 폴더로 watch가 이미 실행 중입니다.")
        return 1
    }
    defer { close(lockFd) }

    let store: Store
    do { store = try Store(dataDir: o.dataDir) } catch {
        err("\(error)")
        return 1
    }

    let stop = StopFlag()
    signal(SIGINT, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    let sources = [SIGINT, SIGTERM].map { sig -> DispatchSourceSignal in
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        source.setEventHandler { stop.set() }
        source.resume()
        return source
    }
    defer { sources.forEach { $0.cancel() } }

    let tracker = MatchTracker(store: store)
    tracker.onNotice = { notice in
        out(noticeText(notice))
        fflush(stdout)
    }
    let logPath = o.logDir.appendingPathComponent("TFT.log").path
    let tailer = LogTailer(
        path: logPath,
        onLine: { line in if let event = LogParser.parse(line) { tracker.handle(event) } },
        onClosed: { tracker.logClosed() })
    let snapshots = SnapshotWatcher(
        path: o.logDir.appendingPathComponent("TFTEoGStats.json").path,
        onSnapshot: { tracker.handle(snapshot: $0) })

    let past = LogImporter.importBackups(in: o.logDir, into: store)
    for failure in past.failures { err("경고: 지난 로그를 읽지 못했습니다. \(failure)") }
    out("지난 로그 확인: \(past.matches.count)판")
    out("추적을 시작합니다. 끝내려면 Ctrl-C를 누르세요.")
    fflush(stdout)
    while !stop.isSet {
        do {
            try store.batch {
                tailer.poll()
                snapshots.poll()
                try tracker.throwIfFailed()
                if let message = tailer.error { throw StoreError(message: message) }
            }
        } catch {
            err("오류: \(error)")
            store.closeDatabase()
            return 1
        }
        for _ in 0..<5 where !stop.isSet { Thread.sleep(forTimeInterval: 0.1) }
    }
    tailer.stop()
    store.closeDatabase()
    out("추적을 끝냅니다.")
    return 0
}

// MARK: - import

func runImport(_ o: Options) -> Int32 {
    var files: [URL] = o.positional.map { expand($0) }
    if files.isEmpty {
        files = LogImporter.backupFiles(in: o.logDir)
        if files.isEmpty {
            out("가져올 로그 파일이 없습니다.")
            return 0
        }
    }
    let store: Store
    do { store = try Store(dataDir: o.dataDir) } catch {
        err("\(error)")
        return 1
    }
    var status: Int32 = 0
    for file in files {
        do {
            let ids = try LogImporter.importFile(file, into: store)
            out("\(file.lastPathComponent): \(ids.count)판")
        } catch {
            err("\(file.lastPathComponent): \(error)")
            status = 1
        }
    }
    store.closeDatabase()
    return status
}

// MARK: - list

func runList(_ o: Options) -> Int32 {
    do {
        guard let store = try openExistingStore(o) else {
            out("저장된 판이 없습니다.")
            return 0
        }
        let matches = try store.listMatches()
        if matches.isEmpty {
            out("저장된 판이 없습니다.")
            return 0
        }
        out([
            pad("id", 14), pad("시작(현지)", 18), pad("길이", 12), pad("큐", 14),
            pad("라운드", 8), pad("구매", 6), pad("보드/전투", 10), "상태",
        ].joined(separator: " "))
        for m in matches {
            out([
                pad(m.id, 14), pad(localTime(m.startedAt), 18), pad(duration(m), 12),
                pad(m.queueType ?? "-", 14), pad(String(m.roundCount), 8), pad(String(m.purchaseCount), 6),
                pad("\(m.coveredPlanningCount)/\(m.planningCount)", 10), m.statusLabel,
            ].joined(separator: " "))
        }
        store.closeDatabase()
        return 0
    } catch {
        err("\(error)")
        return 1
    }
}

// MARK: - show

func boardText(_ board: [BoardPiece]) -> String {
    board.map { piece in
        var text = "\(displayName(piece.championName)) \(piece.starLevel)성"
        if !piece.itemNames.isEmpty { text += " [\(piece.itemNames.map(displayName).joined(separator: ", "))]" }
        return text
    }.joined(separator: ", ")
}

func printRound(_ r: RoundReport, title: String) {
    out("")
    out(title)
    if !r.purchases.isEmpty {
        out("  구매: " + r.purchases.map { p in
            displayName(p.champion) + (p.count > 1 ? " x\(p.count)" : "")
        }.joined(separator: ", "))
    }
    if !r.starUps.isEmpty {
        out("  성급: " + r.starUps.map { "\(displayName($0.champion)) \($0.stars)성" }.joined(separator: ", "))
    }
    if !r.itemDrops.isEmpty {
        out("  아이템: " + r.itemDrops.map { "\(displayName($0.item)) -> \(displayName($0.receiver))" }
            .joined(separator: ", "))
    }
    if let before = r.healthBefore {
        out("  내 체력: \(before)" + (r.healthAfter.map { " -> \($0)" } ?? ""))
    } else if let after = r.healthAfter {
        out("  내 체력: ? -> \(after)")
    }
    if let board = r.board { out("  전투 보드: " + (board.isEmpty ? "(비어 있음)" : boardText(board))) }
}

func runShow(_ o: Options, argument: String) -> Int32 {
    do {
        guard let store = try openExistingStore(o) else {
            err("저장된 판이 없습니다.")
            return 1
        }
        defer { store.closeDatabase() }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let id: String
        switch try store.resolveShow(argument, now: now) {
        case .ok(let found): id = found
        case .notFound:
            err("판을 찾을 수 없습니다: \(argument)")
            return 1
        case .notFinished:
            err("경기가 끝난 뒤 볼 수 있습니다")
            return 1
        case .waitingForReconnect:
            err("경기가 끝난 뒤 볼 수 있습니다 (기록이 끊긴 판은 마지막 이벤트에서 60분이 지나야 볼 수 있습니다)")
            return 1
        case .noneViewable:
            err("볼 수 있는 판이 없습니다")
            return 1
        }
        let me = try store.findMe()
        var mePUUID: String?
        var note: String?
        switch me {
        case .found(let puuid): mePUUID = puuid
        case .unknown(let reason): note = "보드를 생략합니다: \(reason)"
        }
        guard let report = try store.matchReport(id: id, mePUUID: mePUUID, meNote: note) else {
            err("판을 찾을 수 없습니다: \(argument)")
            return 1
        }
        let s = report.summary
        out("판 \(s.id)  시작 \(localTime(s.startedAt))  길이 \(duration(s))  큐 \(s.queueType ?? "-")  \(s.statusLabel)")
        if !report.rounds.isEmpty && !report.namesValid {
            out("라운드 순서가 규칙과 맞지 않아 이름을 ?와 순번으로 표시합니다.")
        }
        if let note = report.meNote {
            out(note)
        } else if mePUUID != nil && s.snapshotCount == 0 {
            out("이 판에는 보드 사본이 없습니다.")
        }
        if let loose = report.loose { printRound(loose, title: "[라운드 없음]") }
        for r in report.rounds {
            let kind = r.kind.map { $0.rawValue } ?? "미확정"
            printRound(r, title: "[라운드 \(r.label)] (\(kind))")
        }
        return 0
    } catch {
        err("\(error)")
        return 1
    }
}

// MARK: - main

func mainEntry(_ arguments: [String]) -> Int32 {
    guard let command = arguments.first else {
        err(usageText)
        return 2
    }
    if command == "-h" || command == "--help" || command == "help" {
        out(usageText)
        return 0
    }
    guard let options = parseOptions(Array(arguments.dropFirst())) else {
        err(usageText)
        return 2
    }
    switch command {
    case "watch":
        guard options.positional.isEmpty else { err(usageText); return 2 }
        return runWatch(options)
    case "import":
        return runImport(options)
    case "list":
        guard options.positional.isEmpty else { err(usageText); return 2 }
        return runList(options)
    case "show":
        guard options.positional.count == 1 else { err(usageText); return 2 }
        return runShow(options, argument: options.positional[0])
    default:
        err(usageText)
        return 2
    }
}

exit(mainEntry(Array(CommandLine.arguments.dropFirst())))
