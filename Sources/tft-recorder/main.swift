import AppKit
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
  watch [--no-screen] [--keep-frames]
                     로그와 스냅샷을 추적해 판마다 DB에 저장한다. TFT 창의 화면도 저장하고 판이 끝나면 판독한다
  import [파일...]    로그 파일을 읽어 저장한다 (인자가 없으면 TFT-backup-*.log 전체)
  analyze [<id|last>] [--keep-frames]
                     저장된 화면을 판독한다 (인자가 없으면 판독이 필요한 판 전체와 60분이 지난 판의 화면 정리)
  augment <id|last> <2-1|3-2|4-2> <이름>
                     고른 증강을 직접 정한다
  list               저장된 판 목록을 최근 순으로 보여 준다
  show <id|last>     끝난 판을 라운드별로 보여 준다

공통 옵션:
  --data-dir <경로>   데이터 폴더 (기본: ~/Library/Application Support/TFTRecorder)
  --log-dir <경로>    로그 폴더 (기본: ~/Library/Logs/TFT)
  --no-screen        (watch) 화면 저장과 판독을 끈다
  --keep-frames      (watch, analyze) 그 판의 화면을 지우지 않고 보관 표시를 남긴다
"""

// MARK: - Options

struct Options {
    var dataDir: URL
    var logDir: URL
    var positional: [String] = []
    var noScreen = false
    var keepFrames = false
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
        } else if arg == "--no-screen" {
            options.noScreen = true
        } else if arg == "--keep-frames" {
            options.keepFrames = true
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

// MARK: - Store access

func openExistingStore(_ o: Options) throws -> Store? {
    guard FileManager.default.fileExists(atPath: Store.dbPath(in: o.dataDir)) else { return nil }
    return try Store(dataDir: o.dataDir)
}

// MARK: - watch

/// Lines that other threads print. One lock keeps the lines whole.
let outputLock = NSLock()

func say(_ text: String) {
    outputLock.lock()
    print(text)
    fflush(stdout)
    outputLock.unlock()
}

func noticeText(_ notice: TrackerNotice) -> String {
    switch notice {
    case .matchStarted(let id): return "판 시작: \(id)"
    case .matchEnded(let id, let reason): return "판 끝: \(id) (\(reason == "left" ? "끝남" : "기록 끊김"))"
    case .snapshotSaved(let id): return "스냅샷 저장: 판 \(id)"
    }
}

/// Matches that ended since the last look. The tracker reports an end before its transaction
/// commits, so the main loop takes them after the commit.
final class EndedMatches: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(id: String, reason: String)] = []
    func add(_ id: String, _ reason: String) { lock.lock(); items.append((id, reason)); lock.unlock() }
    func drain() -> [(id: String, reason: String)] {
        lock.lock(); defer { lock.unlock() }
        let out = items
        items = []
        return out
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
    // With the lock held, no other watch writes here: partial screenshots of a stopped capture go.
    CaptureRules.removeStaleParts(dataDir: o.dataDir)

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

    let ended = EndedMatches()
    let tracker = MatchTracker(store: store)
    tracker.onNotice = { notice in
        say(noticeText(notice))
        if case .matchEnded(let id, let reason) = notice { ended.add(id, reason) }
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
    say("지난 로그 확인: \(past.matches.count)판")
    say("추적을 시작합니다. 끝내려면 Ctrl-C를 누르세요.")

    var worker: AnalysisWorker?
    var capturer: CaptureRunner?
    var startedMidMatch: String?
    var firstPoll = true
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
            stop.set()
            capturer?.stopAndWait(timeout: 2)
            worker?.join(timeout: 30)
            store.closeDatabase()
            return 1
        }
        let finishedMatches = ended.drain()
        if firstPoll {
            // The first poll rereads the whole log. Its matches are old: no capture, no reading.
            firstPoll = false
            startedMidMatch = tracker.live.value.matchId
            if !o.noScreen {
                // The window server connection must exist before the first capture.
                MainActor.assumeIsolated { _ = NSApplication.shared }
                let w = AnalysisWorker(
                    dataDir: o.dataDir, live: tracker.live, stop: stop, keepFrames: o.keepFrames, say: { say($0) })
                w.start()
                worker = w
                if ScreenPermission.ensure() {
                    let capture = WindowCapture(dataDir: o.dataDir, keepFrames: o.keepFrames)
                    let runner = CaptureRunner(
                        dataDir: o.dataDir, live: tracker.live,
                        capture: { id, at in capture.capture(matchId: id, requestedAt: at) },
                        notify: { say($0) })
                    runner.start()
                    capturer = runner
                } else {
                    say(ScreenPermission.guidance)
                }
            }
        } else {
            for item in finishedMatches {
                if let summary = try? store.match(id: item.id), item.reason == "left",
                   let warning = HealthCheck.warning(for: summary, startedMidMatch: startedMidMatch == item.id)
                {
                    say(warning)
                }
                // A match with a cut log is not viewable for 60 minutes. `analyze` reads it later.
                if item.reason == "left" { worker?.enqueue(item.id) }
            }
        }
        for _ in 0..<5 where !stop.isSet { Thread.sleep(forTimeInterval: 0.1) }
    }
    tailer.stop()
    // A capture in progress gets up to two seconds to finish its file.
    capturer?.stopAndWait(timeout: 2)
    worker?.join(timeout: 30)
    store.closeDatabase()
    say("추적을 끝냅니다.")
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

/// Column `화면` of `list`.
func screenLabel(_ id: String, state: String?, dataDir: URL) -> String {
    switch state {
    case "done": return "판독됨"
    case "unsupported": return "지원 안 함"
    case "no_hud": return "HUD 못 찾음"
    default:
        let dir = CaptureRules.framesDirectory(dataDir: dataDir, matchId: id)
        return ScreenAnalyzer.listFrames(in: dir).isEmpty ? "-" : "대기"
    }
}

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
        let screenStates = try store.screenStates()
        out([
            pad("id", 14), pad("시작(현지)", 18), pad("길이", 12), pad("큐", 14),
            pad("라운드", 8), pad("구매", 6), pad("보드/전투", 10), pad("상태", 10), "화면",
        ].joined(separator: " "))
        for m in matches {
            out([
                pad(m.id, 14), pad(localTime(m.startedAt), 18), pad(duration(m), 12),
                pad(m.queueType ?? "-", 14), pad(String(m.roundCount), 8), pad(String(m.purchaseCount), 6),
                pad("\(m.coveredPlanningCount)/\(m.planningCount)", 10), pad(m.statusLabel, 10),
                screenLabel(m.id, state: screenStates[m.id], dataDir: o.dataDir),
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

func printRound(_ r: RoundReport, title: String, matchId: String = "") {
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
    if let screen = r.screen { printScreen(screen, matchId: matchId) }
}

func printScreen(_ screen: RoundScreen, matchId: String) {
    if let a = screen.goldStart, let b = screen.goldEnd { out("  골드: \(a) -> \(b)") }
    if let a = screen.levelStart, let b = screen.levelEnd { out("  레벨: " + (a == b ? "\(b)" : "\(a) -> \(b)")) }
    for line in TraitRules.describe(screen.traits) { out("  " + line) }
    for line in BoardRules.describe(screen.placement) { out("  " + line) }
    if screen.newShops > 0 { out("  새로 본 상점: \(screen.newShops)번") }
    if !screen.offers.isEmpty {
        out("  증강 선택지: " + screen.offers.map { $0.joined(separator: " / ") }.joined(separator: " -> "))
    }
    if let no = screen.pickNo, let pick = screen.pick {
        switch pick.source {
        case "auto": out("  고른 증강: \(pick.name ?? "-") (자동)")
        case "manual": out("  고른 증강: \(pick.name ?? "-")")
        default:
            out("  고른 증강: 확인 필요: tft-recorder augment \(matchId) \(AugmentRounds.names[no - 1]) <이름>")
        }
    }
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
        if let analysis = report.screenAnalysis {
            switch analysis.state {
            case "done": if !analysis.verified { out("이 창 크기는 정확도를 재지 않았습니다") }
            case "unsupported": out("화면 판독: 지원하지 않는 창 크기라 판독하지 않았습니다.")
            default: out("화면 판독: 화면에서 HUD를 찾지 못했습니다.")
            }
        }
        for pick in report.unplacedPicks where pick.source == "manual" {
            out("고른 증강(직접 정함): \(AugmentRounds.names[pick.pickNo - 1]) \(pick.name ?? "-")")
        }
        if let loose = report.loose { printRound(loose, title: "[라운드 없음]", matchId: s.id) }
        for r in report.rounds {
            let kind = r.kind.map { $0.rawValue } ?? "미확정"
            printRound(r, title: "[라운드 \(r.label)] (\(kind))", matchId: s.id)
        }
        return 0
    } catch {
        err("\(error)")
        return 1
    }
}

// MARK: - analyze

/// A reason to refuse `analyze`, or nil. Only the executable name of TFT is read, never arguments.
func runningMatchReason(_ store: Store, dataDir: URL) -> String? {
    let fd = open(dataDir.appendingPathComponent("watch.lock").path, O_RDWR | O_CREAT, 0o600)
    var watchRuns = false
    if fd >= 0 {
        if flock(fd, LOCK_EX | LOCK_NB) != 0 { watchRuns = true }
        close(fd)
    }
    return AnalyzeGate.refusal(
        watchLockHeld: watchRuns,
        tftRunning: ProcessCheck.isRunning(executableName: AnalyzeGate.tftExecutable),
        hasOpenRow: ((try? store.listMatches()) ?? []).contains { $0.startedAt != nil && $0.endedAt == nil }
    )?.message
}

/// Tells `analyze` to stop when a match starts while it works. Looks every 5 seconds.
final class MatchWatchdog: @unchecked Sendable {
    private let dataDir: URL
    private let lock = NSLock()
    private var store: Store?
    private var checkedAt = Date.distantPast
    private var tripped = false

    init(dataDir: URL) { self.dataDir = dataDir }

    var shouldStop: Bool {
        lock.lock(); defer { lock.unlock() }
        if tripped { return true }
        if Date().timeIntervalSince(checkedAt) < 5 { return false }
        checkedAt = Date()
        if store == nil { store = try? Store(dataDir: dataDir) }
        if let store, runningMatchReason(store, dataDir: dataDir) != nil { tripped = true }
        return tripped
    }
}

func runAnalyze(_ o: Options) -> Int32 {
    guard o.positional.count <= 1 else { err(usageText); return 2 }
    do {
        guard FileManager.default.fileExists(atPath: Store.dbPath(in: o.dataDir)) else {
            err("저장된 판이 없습니다.")
            return 1
        }
        let store = try Store(dataDir: o.dataDir, durable: true)
        defer { store.closeDatabase() }
        if let reason = runningMatchReason(store, dataDir: o.dataDir) {
            err(reason)
            return 1
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let analyzer = ScreenAnalyzer(
            store: store, reader: HUDReader(), options: AnalyzerOptions(keepFrames: o.keepFrames))
        var targets: [String] = []
        let explicit = o.positional.first
        if let argument = explicit {
            switch try store.resolveShow(argument, now: now) {
            case .ok(let id): targets = [id]
            case .notFound:
                err("판을 찾을 수 없습니다: \(argument)")
                return 1
            case .notFinished:
                err("진행 중인 판은 판독할 수 없습니다: \(argument)")
                return 1
            case .waitingForReconnect:
                err("기록이 끊긴 판은 마지막 이벤트에서 60분이 지나야 판독할 수 있습니다: \(argument)")
                return 1
            case .noneViewable:
                err("볼 수 있는 판이 없습니다")
                return 1
            }
        } else {
            for m in try store.listMatches().reversed() where analyzer.needsAnalysis(matchId: m.id) {
                if case .ok = try store.resolveShow(m.id, now: now) {
                    targets.append(m.id)
                } else {
                    out("건너뜀 (아직 볼 수 없는 판): \(m.id)")
                }
            }
        }
        let watchdog = MatchWatchdog(dataDir: o.dataDir)
        var status: Int32 = 0
        var traitsTried = Set<String>()
        var placementTried = Set<String>()
        var scanWork = false
        /// Reads the traits of a match and prints the result. Returns the outcome.
        func readTraits(_ id: String, always: Bool) -> TraitOutcome {
            traitsTried.insert(id)
            let outcome = analyzer.readTraits(matchId: id) { watchdog.shouldStop }
            switch outcome {
            case .read(let frames):
                scanWork = true
                if frames > 0 || always { out("시너지 판독: \(id) (\(frames)장)") }
            case .failed(let message):
                scanWork = true
                status = 1
                out("시너지 판독 실패: \(id) (\(message))")
            case .locked:
                scanWork = true
                status = 1
                out("다른 프로세스가 같은 판을 판독하고 있습니다: \(id)")
            case .cancelled:
                scanWork = true
                status = 1
                out("시너지 판독을 멈췄습니다: \(id)")
            case .notDue: break
            }
            return outcome
        }
        /// Reads the units of a match and prints the result. Returns the outcome.
        func readPlacement(_ id: String, always: Bool) -> PlacementOutcome {
            placementTried.insert(id)
            let outcome = analyzer.readPlacement(matchId: id) { watchdog.shouldStop }
            switch outcome {
            case .read(let frames):
                scanWork = true
                if frames > 0 || always { out("배치 판독: \(id) (\(frames)장)") }
            case .failed(let message):
                scanWork = true
                status = 1
                out("배치 판독 실패: \(id) (\(message))")
            case .locked:
                scanWork = true
                status = 1
                out("다른 프로세스가 같은 판을 판독하고 있습니다: \(id)")
            case .cancelled:
                scanWork = true
                status = 1
                out("배치 판독을 멈췄습니다: \(id)")
            case .notDue: break
            }
            return outcome
        }
        for id in targets {
            out("화면 판독 중: \(id)")
            fflush(stdout)
            let started = Date()
            let outcome = analyzer.analyze(matchId: id) { watchdog.shouldStop }
            // A cleaned match keeps its planning frames: its traits and units can still be read from them.
            if outcome == .alreadyCleaned, explicit != nil {
                var readNow = false
                if try store.traitsPending().contains(id), case .read = readTraits(id, always: true) { readNow = true }
                if try store.placementPending().contains(id), case .read = readPlacement(id, always: true) {
                    readNow = true
                }
                if readNow { continue }
            }
            for line in AnalysisWorker.describe(id, outcome) { out(line) }
            out(String(format: "걸린 시간: %.1f초", Date().timeIntervalSince(started)))
            switch outcome {
            case .analyzed: break
            case .alreadyCleaned:
                status = 1
                if explicit != nil { err("이미 화면을 정리한 판입니다") }
            case .noFrames, .locked, .refused, .cancelled, .failed: status = 1
            }
        }
        let traitIds = try store.traitsPending().filter { explicit == nil || targets.contains($0) }
        for id in traitIds where !traitsTried.contains(id) { _ = readTraits(id, always: targets.isEmpty) }
        let placementIds = try store.placementPending().filter { explicit == nil || targets.contains($0) }
        for id in placementIds where !placementTried.contains(id) { _ = readPlacement(id, always: targets.isEmpty) }
        if explicit == nil {
            if targets.isEmpty, !scanWork { out("판독할 화면이 없습니다.") }
            // Overdue cleanups, with the same checks as `watch`.
            if !o.keepFrames {
                for id in try store.cleanupPending() {
                    if case .cleaned(let deleted, let kept) = analyzer.cleanup(
                        matchId: id, isMatchRunning: { watchdog.shouldStop }), deleted > 0
                    {
                        out("화면 정리: \(id) (지운 화면 \(deleted)장, 남긴 화면 \(kept)장)")
                    }
                }
            }
        }
        return status
    } catch {
        err("\(error)")
        return 1
    }
}

// MARK: - augment

func runAugment(_ o: Options) -> Int32 {
    guard o.positional.count >= 3, let pickNo = AugmentRounds.pickNo(roundName: o.positional[1]) else {
        err(usageText)
        return 2
    }
    let name = o.positional.dropFirst(2).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { err(usageText); return 2 }
    do {
        guard let store = try openExistingStore(o) else {
            err("저장된 판이 없습니다.")
            return 1
        }
        defer { store.closeDatabase() }
        let argument = o.positional[0]
        switch try store.resolveShow(argument, now: Int64(Date().timeIntervalSince1970 * 1000)) {
        case .ok(let id):
            try store.setManualPick(matchId: id, pickNo: pickNo, name: name)
            out("고른 증강을 저장했습니다: 판 \(id) 라운드 \(o.positional[1]) \(name)")
            return 0
        case .notFound:
            err("판을 찾을 수 없습니다: \(argument)")
        case .notFinished, .waitingForReconnect:
            err("경기가 끝난 뒤 정할 수 있습니다")
        case .noneViewable:
            err("볼 수 있는 판이 없습니다")
        }
        return 1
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
    if !["watch", "analyze"].contains(command), options.noScreen || options.keepFrames {
        err(usageText)
        return 2
    }
    switch command {
    case "watch":
        guard options.positional.isEmpty else { err(usageText); return 2 }
        return runWatch(options)
    case "import":
        return runImport(options)
    case "analyze":
        guard !options.noScreen else { err(usageText); return 2 }
        return runAnalyze(options)
    case "augment":
        guard !options.noScreen, !options.keepFrames else { err(usageText); return 2 }
        return runAugment(options)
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
