import Foundation

// MARK: - Results

public struct AnalysisReport: Equatable, Sendable {
    /// `done`, `unsupported` or `no_hud`.
    public var state: String
    /// Screenshots that were read (all of them for `unsupported`).
    public var frames: Int
    public var hudFrames: Int
    public var stageMismatch: Int
    public var stageChecked: Int
    public var verified: Bool
    /// Screenshots that the cleanup will keep (the key frames).
    public var kept: Int
    public var deleted: Int
    /// One-line messages for the user.
    public var notes: [String]
}

public enum AnalysisOutcome: Equatable, Sendable {
    case analyzed(AnalysisReport)
    /// The match cannot be shown yet, or does not exist.
    case refused(String)
    /// Another process analyzes the same match.
    case locked
    /// The cleanup of this match began. A new run would lose data.
    case alreadyCleaned
    case noFrames
    case cancelled
    case failed(String)
}

public struct AnalyzerOptions: Sendable {
    public var keepFrames: Bool
    /// Threads that read screenshots.
    public var concurrency: Int

    public init(keepFrames: Bool = false, concurrency: Int = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount))) {
        self.keepFrames = keepFrames
        self.concurrency = max(1, concurrency)
    }
}

/// One screenshot after reading.
public struct ReadFrame: Sendable {
    public var at: Int64
    public var url: URL
    public var read: FrameRead
}

// MARK: - Interpretation (no files, no database)

/// Turns the readings of one match into the rows of schema 2.
public enum ScreenInterpreter {
    /// Screenshots this close to a draft/combat mark are not compared with the clock round.
    public static let boundaryMs: Int64 = 3000
    /// Window before a `planning` mark in which a key screenshot is kept.
    public static let planningKeepMs: Int64 = 2000
    /// The after-pick screenshots start this long after the last offer screenshot.
    public static let afterPickDelayMs: Int64 = 1000
    /// Share of mismatching screens above which the user is told.
    public static let mismatchNoticeShare = 0.05

    public struct Output: Sendable {
        public var readings: [ReadingRow] = []
        public var offers: [OfferRow] = []
        public var picks: [PickRow] = []
        public var keyFrames: [KeyFrameRow] = []
        public var stageMismatch = 0
        public var stageChecked = 0
        public var notes: [String] = []
        public var cancelled = false
    }

    static func stageValue(_ stage: String) -> Int {
        // "3-5" -> 35. Names are one digit, a dash and one digit.
        let parts = stage.split(separator: "-").compactMap { Int($0) }
        return parts.count == 2 ? parts[0] * 10 + parts[1] : 0
    }

    static func shopJSON(_ slots: [ShopSlot]) -> String {
        let values: [Any] = slots.map { slot in
            switch slot {
            case .empty: return ""
            case .name(let n): return n
            case .unread: return NSNull()
            }
        }
        let data = (try? JSONSerialization.data(withJSONObject: values, options: [.withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Level readings that count: 1 to 11. The first level and every higher level need two readings
    /// in a row (screens without a level are skipped) and are dated by the first of them.
    /// A lower level is dropped. Returns the level of each screenshot and the indexes where it rose.
    static func confirmLevels(_ frames: [ReadFrame]) -> (levels: [Int?], rises: [Int]) {
        var accepted = [Int?](repeating: nil, count: frames.count)
        var rises: [Int] = []
        var current: Int?
        var pending: (level: Int, index: Int)?
        for (i, f) in frames.enumerated() {
            guard let l = f.read.reading.level, (1...11).contains(l) else { continue }
            if let now = current, l < now { continue }
            if l == current {
                pending = nil
                accepted[i] = l
            } else if let p = pending, p.level == l {
                if current != nil { rises.append(p.index) }
                current = l
                accepted[p.index] = l
                accepted[i] = l
                pending = nil
            } else {
                pending = (l, i)
            }
        }
        return (accepted, rises)
    }

    /// Experience that counts. It needs a level from the same screenshot. Inside a level it never goes
    /// down. A value that is higher than the last one (or new in a level) needs the next reading to be
    /// at least as high in the same level, or in a higher level. The value is dated by its own screenshot.
    static func confirmXP(_ frames: [ReadFrame], levels: [Int?]) -> [String?] {
        var out = [String?](repeating: nil, count: frames.count)
        var candidates: [(index: Int, level: Int, value: Int)] = []
        for (i, f) in frames.enumerated() {
            guard let level = levels[i], let xp = f.read.reading.xp, let parts = xpParts(xp) else { continue }
            candidates.append((i, level, parts.0))
        }
        var last: (level: Int, value: Int)?
        for (k, c) in candidates.enumerated() {
            if let l = last, l.level == c.level {
                if c.value < l.value { continue }
                if c.value == l.value {
                    out[c.index] = frames[c.index].read.reading.xp
                    continue
                }
            }
            guard k + 1 < candidates.count else { continue }
            let next = candidates[k + 1]
            guard next.level > c.level || (next.level == c.level && next.value >= c.value) else { continue }
            out[c.index] = frames[c.index].read.reading.xp
            last = (c.level, c.value)
        }
        return out
    }

    static func xpParts(_ xp: String) -> (Int, Int)? {
        let parts = xp.split(separator: "/").compactMap { Int($0) }
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }

    public static func interpret(
        frames: [ReadFrame], timeline: RoundTimeline, reader: FrameReader, shouldStop: () -> Bool = { false }
    ) -> Output {
        var out = Output()
        var maxStage = 0
        var lastValue: [String: String] = [:]
        var lastOrdinal: [String: Int] = [:]
        var previousShop: (slots: [ShopSlot], art: [[UInt8]])?
        var accepted: [(frame: ReadFrame, reading: HUDReading)] = []
        let (levels, rises) = confirmLevels(frames)
        let xps = confirmXP(frames, levels: levels)

        /// A reading is stored when its value changed, and for the first reading of each round
        /// even if the value is the same.
        func store(_ kind: String, _ value: String, at: Int64, ordinal: Int) {
            guard lastValue[kind] != value || lastOrdinal[kind] != ordinal else { return }
            out.readings.append(ReadingRow(at: at, kind: kind, value: value))
            lastValue[kind] = value
            lastOrdinal[kind] = ordinal
        }

        let closeMarks = timeline.rounds.compactMap(\.endAt)
        for (i, frame) in frames.enumerated() {
            if shouldStop() {
                out.cancelled = true
                return out
            }
            var r = frame.read.reading
            let ordinal = timeline.ordinal(forEventAt: frame.at) ?? -1
            r.level = levels[i]
            r.xp = xps[i]
            if let stage = r.stage {
                let value = stageValue(stage)
                if value < maxStage { r.stage = nil } else { maxStage = value }
            }
            if let gold = r.gold { store("gold", String(gold), at: frame.at, ordinal: ordinal) }
            if let level = r.level { store("level", String(level), at: frame.at, ordinal: ordinal) }
            if let xp = r.xp { store("xp", xp, at: frame.at, ordinal: ordinal) }
            if let slots = r.shop, let art = frame.read.shopArt {
                let merged = ShopRules.inherit(
                    slots, art: art, previousSlots: previousShop?.slots, previousArt: previousShop?.art)
                store("shop", shopJSON(merged), at: frame.at, ordinal: ordinal)
                previousShop = (merged, art)
                r.shop = merged
            } else {
                previousShop = nil
            }
            // The clock round and the screen round must agree, except near a boundary.
            if timeline.namesValid, let stage = r.stage, ordinal >= 0,
               !closeMarks.contains(where: { abs($0 - frame.at) <= boundaryMs })
            {
                out.stageChecked += 1
                if timeline.label(ordinal: ordinal) != stage { out.stageMismatch += 1 }
            }
            accepted.append((frame, r))
        }
        if out.stageChecked > 0, Double(out.stageMismatch) > Double(out.stageChecked) * mismatchNoticeShare {
            out.notes.append(
                "화면의 라운드와 시각 기준 라운드가 \(out.stageChecked)장 중 \(out.stageMismatch)장에서 다릅니다. 라운드 배정을 확인하세요.")
        }

        // Key screenshots: the last one before each `planning` mark, and the first with a new level.
        var keys = Set<KeyFrameRow>()
        for mark in timeline.planningMarks {
            if let f = frames.last(where: { $0.at <= mark && $0.at >= mark - planningKeepMs }) {
                keys.insert(KeyFrameRow(at: f.at, reason: "planning"))
            }
        }
        for i in rises { keys.insert(KeyFrameRow(at: frames[i].at, reason: "level")) }

        if timeline.namesValid {
            augments(frames: accepted, timeline: timeline, reader: reader, into: &out, keys: &keys, shouldStop: shouldStop)
        }
        out.keyFrames = keys.sorted { ($0.at, $0.reason) < ($1.at, $1.reason) }
        return out
    }

    private static func augments(
        frames: [(frame: ReadFrame, reading: HUDReading)], timeline: RoundTimeline, reader: FrameReader,
        into out: inout Output, keys: inout Set<KeyFrameRow>, shouldStop: () -> Bool
    ) {
        for (index, ordinal) in AugmentRounds.ordinals.enumerated() {
            if shouldStop() {
                out.cancelled = true
                return
            }
            let pickNo = index + 1
            guard ordinal <= timeline.rounds.count else { continue }
            let round = timeline.rounds[ordinal - 1]
            let start = ordinal >= 2 ? timeline.rounds[ordinal - 2].endAt : nil
            let end = round.planningAt ?? round.endAt ?? Int64.max
            let inWindow = frames.filter { f in
                f.frame.at <= end && (start.map { f.frame.at > $0 - 500 } ?? true)
            }

            // Names are settled per slot first: a card that fades in or out is often misread.
            var fixed: [[Int: AugmentNames.Fixed]] = [[:], [:], [:]]
            let offerFrames = inWindow.indices.filter { inWindow[$0].reading.augmentOffer != nil }
            let clearFrames = offerFrames.filter { !inWindow[$0].frame.read.offerFading }
                .map { (frame: $0, at: inWindow[$0].frame.at) }
            for slot in 0..<3 {
                var seen: [AugmentNames.Seen] = []
                for (i, f) in inWindow.enumerated() {
                    guard let name = f.reading.augmentOffer?[slot] else { continue }
                    let c = slot < f.frame.read.offerConfidence.count ? f.frame.read.offerConfidence[slot] : 0
                    seen.append(AugmentNames.Seen(
                        frame: i, at: f.frame.at, name: name, confidence: c, fading: f.frame.read.offerFading))
                }
                var variantCache: [Int: [[Float]]?] = [:]
                func variants(_ i: Int) -> [[Float]]? {
                    if let cached = variantCache[i] { return cached }
                    let v = reader.cardVariants(frameAt: inWindow[i].frame.url, slot: slot)
                    variantCache[i] = .some(v)
                    return v
                }
                let settled = AugmentNames.settle(seen, clearFrames: clearFrames) { a, b in
                    guard let va = variants(a), let vb = variants(b), !va.isEmpty, !vb.isEmpty else { return false }
                    let score = max(
                        AugmentMatcher.bestScore(icon: va[va.count / 2], variants: vb),
                        AugmentMatcher.bestScore(icon: vb[vb.count / 2], variants: va))
                    return score >= AugmentNames.sameCardScore
                }
                for f in settled { fixed[slot][f.frame] = f }
            }

            // The offers in the order they were seen. A card that is not read keeps its old name.
            var current: [String?] = [nil, nil, nil]
            var lastOfferAt: Int64?
            // The card picture comes from a clear screenshot when there is one, else from a fading one.
            var best: [String: (fading: Bool, confidence: Float, frame: ReadFrame, slot: Int)] = [:]
            // Every change of the names as they were read keeps its screenshot, also when the settled
            // offer stays the same: the first readable screenshot and the evidence of a fix survive cleanup.
            var currentRead: [String?] = [nil, nil, nil]
            for (i, f) in inWindow.enumerated() {
                guard let offer = f.reading.augmentOffer else { continue }
                lastOfferAt = f.frame.at
                let read = (0..<3).map { offer[$0] ?? currentRead[$0] }
                if read != currentRead {
                    currentRead = read
                    keys.insert(KeyFrameRow(at: f.frame.at, reason: "offer"))
                }
                var merged = current
                for slot in 0..<3 {
                    guard let settled = fixed[slot][i] else { continue }
                    let name = settled.name
                    merged[slot] = name
                    let c = slot < f.frame.read.offerConfidence.count ? f.frame.read.offerConfidence[slot] : 0
                    let fading = f.frame.read.offerFading
                    if !settled.corrected,
                       best[name].map({ $0.fading != fading ? $0.fading : c > $0.confidence }) ?? true
                    {
                        best[name] = (fading, c, f.frame, slot)
                    }
                }
                if merged != current {
                    current = merged
                    for slot in 0..<3 {
                        if let name = merged[slot] {
                            out.offers.append(OfferRow(pickNo: pickNo, at: f.frame.at, slot: slot + 1, name: name))
                        }
                    }
                    keys.insert(KeyFrameRow(at: f.frame.at, reason: "offer"))
                }
            }
            guard let lastOffer = lastOfferAt else { continue }

            // After the cards are gone, the new icon is the newest of the owned augments.
            let afterAll = inWindow.filter { $0.frame.at >= lastOffer + afterPickDelayMs && $0.reading.augmentOffer == nil }
            let after = AugmentMatcher.spread(count: afterAll.count).map { afterAll[$0] }
            var candidates: [String: [[Float]]] = [:]
            for (name, source) in best.sorted(by: { $0.key < $1.key }) {
                if let variants = reader.cardVariants(frameAt: source.frame.url, slot: source.slot) {
                    candidates[name] = variants
                }
            }
            var decisions: [AugmentMatcher.FrameDecision] = []
            var scored: [(at: Int64, decision: AugmentMatcher.FrameDecision)] = []
            for f in after {
                guard let icon = reader.ownedIcon(frameAt: f.frame.url, count: pickNo) else { continue }
                var scores: [String: Double] = [:]
                for (name, variants) in candidates { scores[name] = AugmentMatcher.bestScore(icon: icon, variants: variants) }
                let decision = AugmentMatcher.decide(scores: scores)
                decisions.append(decision)
                scored.append((f.frame.at, decision))
            }
            var verdict = AugmentMatcher.combine(decisions)
            // A name that only fading screenshots show can be a misread. Without any clear offer
            // screenshot the flag says nothing about the names.
            if case .auto(let name, _) = verdict, best[name]?.fading == true, !clearFrames.isEmpty { verdict = .unknown }
            switch verdict {
            case .auto(let name, let score):
                out.picks.append(PickRow(pickNo: pickNo, name: name, source: "auto", score: score))
                if let at = scored.max(by: { $0.decision.score < $1.decision.score })?.at {
                    keys.insert(KeyFrameRow(at: at, reason: "pick"))
                }
            case .unknown:
                out.picks.append(PickRow(pickNo: pickNo, name: nil, source: "unknown", score: nil))
                if let at = scored.first?.at { keys.insert(KeyFrameRow(at: at, reason: "pick")) }
            }
        }
    }
}

// MARK: - Cleanup

public enum FrameCleanup {
    /// Deletes screenshots. Only plain files named `<13 digits>.heic` directly in `dir`.
    /// A symbolic link is never followed. Returns the number of deleted files.
    @discardableResult
    public static func remove(_ files: [URL], in dir: URL) -> Int {
        var count = 0
        for file in files {
            guard file.deletingLastPathComponent().standardizedFileURL.path == dir.standardizedFileURL.path,
                  CaptureRules.isFrameFileName(file.lastPathComponent)
            else { continue }
            var st = stat()
            guard lstat(file.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            if unlink(file.path) == 0 { count += 1 }
        }
        return count
    }
}

// MARK: - Analyzer

private final class ResultSlots: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Item?]
    private var next = 0
    private var cancelled = false

    enum Item: Sendable {
        case read(FrameRead, WindowFit)
        case unsupported
        case failed
    }

    init(count: Int) { items = Array(repeating: nil, count: count) }

    func take() -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, next < items.count else { return nil }
        next += 1
        return next - 1
    }

    func set(_ index: Int, _ item: Item) {
        lock.lock(); items[index] = item; lock.unlock()
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    var wasCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    var all: [Item?] { lock.lock(); defer { lock.unlock() }; return items }
}

private final class TraitSlots: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Item?]
    private var next = 0
    private var cancelled = false

    enum Item: Sendable {
        /// The rows of a frame. Nil: the panel is not visible.
        case read([TraitRow]?)
        case skipped
        case failed
    }

    init(count: Int) { items = Array(repeating: nil, count: count) }

    func take() -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, next < items.count else { return nil }
        next += 1
        return next - 1
    }

    func set(_ index: Int, _ item: Item) {
        lock.lock(); items[index] = item; lock.unlock()
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    var wasCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    var all: [Item?] { lock.lock(); defer { lock.unlock() }; return items }
}

private final class UnitSlots: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Item?]
    private var next = 0
    private var cancelled = false

    enum Item: Sendable {
        /// The bars of a frame. Nil: the board is not visible.
        case read([UnitBar]?)
        case skipped
        case failed
    }

    init(count: Int) { items = Array(repeating: nil, count: count) }

    func take() -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, next < items.count else { return nil }
        next += 1
        return next - 1
    }

    func set(_ index: Int, _ item: Item) {
        lock.lock(); items[index] = item; lock.unlock()
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    var wasCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    var all: [Item?] { lock.lock(); defer { lock.unlock() }; return items }
}

public enum PlacementOutcome: Equatable, Sendable {
    /// The number of frames with a visible board.
    case read(frames: Int)
    case notDue, locked, cancelled
    case failed(String)
}

public enum TraitOutcome: Equatable, Sendable {
    /// The number of frames with a visible panel.
    case read(frames: Int)
    case notDue, locked, cancelled
    case failed(String)
}

public enum CleanupOutcome: Equatable, Sendable {
    case cleaned(deleted: Int, kept: Int)
    /// A condition does not hold (yet).
    case notDue
}

/// Analyzes the screenshots of one finished match and, much later, cleans them up.
/// Uses its own `Store` connection.
public final class ScreenAnalyzer {
    public let store: Store
    public let reader: FrameReader
    public var options: AnalyzerOptions
    /// The clock, in epoch ms. Tests replace it.
    public var now: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    /// Writes the result. Tests replace it to make the commit fail.
    var persist: (Store, ScreenResult) throws -> Void = { try $0.writeScreenResult($1) }
    /// Whether `readPlacement` stores names. Tests switch it off to check the cells-only path.
    var storesNames = BoardRules.storesNames

    public init(store: Store, reader: FrameReader, options: AnalyzerOptions = AnalyzerOptions()) {
        self.store = store
        self.reader = reader
        self.options = options
    }

    /// Screenshots of a match: plain files named `<epoch ms>.heic`, oldest first.
    public static func listFrames(in dir: URL) -> [(at: Int64, url: URL)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var out: [(Int64, URL)] = []
        for name in names {
            guard let at = CaptureRules.epochMs(ofFrameFileName: name) else { continue }
            let url = dir.appendingPathComponent(name)
            var st = stat()
            guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            out.append((at, url))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// True if the match has screenshots and no up-to-date analysis: no analysis, a state other than
    /// `done`, an analysis of another end time, or newer screenshots. A match whose cleanup began is
    /// never analyzed again.
    public func needsAnalysis(matchId: String) -> Bool {
        let dir = CaptureRules.framesDirectory(dataDir: store.dataDir, matchId: matchId)
        let files = Self.listFrames(in: dir)
        if files.isEmpty { return false }
        guard let row = try? store.screenAnalysis(matchId: matchId) else { return true }
        if row.cleanedAt != nil { return false }
        let ended = (try? store.match(id: matchId))??.endedAt
        return row.state != "done" || row.matchEndedAt != ended || (files.last?.at ?? 0) > row.lastFrameAt
    }

    /// `shouldStop` is asked often and from several threads. A true answer ends the analysis
    /// at the next screenshot without writing anything.
    public func analyze(matchId: String, shouldStop: @escaping @Sendable () -> Bool = { false }) -> AnalysisOutcome {
        do {
            return try run(matchId: matchId, shouldStop: shouldStop)
        } catch {
            return .failed("\(error)")
        }
    }

    private func viewable(_ matchId: String) throws -> (ok: Bool, message: String) {
        switch try store.resolveShow(matchId, now: now()) {
        case .ok: return (true, "")
        case .notFound: return (false, "판을 찾을 수 없습니다: \(matchId)")
        case .notFinished: return (false, "진행 중인 판은 판독할 수 없습니다: \(matchId)")
        case .waitingForReconnect: return (false, "기록이 끊긴 판은 마지막 이벤트에서 60분이 지나야 판독할 수 있습니다: \(matchId)")
        case .noneViewable: return (false, "볼 수 있는 판이 없습니다")
        }
    }

    private func run(matchId: String, shouldStop: @escaping @Sendable () -> Bool) throws -> AnalysisOutcome {
        guard CaptureRules.isSafeMatchId(matchId) else { return .refused("판 id를 쓸 수 없습니다") }
        let check = try viewable(matchId)
        if !check.ok { return .refused(check.message) }
        let endedAtStart = try store.match(id: matchId)?.endedAt
        let dir = CaptureRules.framesDirectory(dataDir: store.dataDir, matchId: matchId)
        var dirStat = stat()
        guard lstat(dir.path, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else { return .noFrames }

        // One analysis per match at a time, across processes.
        let lockFd = open(dir.appendingPathComponent(".lock").path, O_RDWR | O_CREAT, 0o600)
        guard lockFd >= 0 else { return .failed("잠금 파일을 만들 수 없습니다") }
        defer { close(lockFd) }
        if flock(lockFd, LOCK_EX | LOCK_NB) != 0 { return .locked }

        let files = Self.listFrames(in: dir)
        if files.isEmpty { return .noFrames }
        let previous = try store.screenAnalysis(matchId: matchId)
        if previous?.cleanedAt != nil { return .alreadyCleaned }
        // `--keep-frames` leaves its mark first, whatever the analysis finds.
        if options.keepFrames { CaptureRules.markKept(dataDir: store.dataDir, matchId: matchId) }

        // Read the screenshots on several threads. Files that appear later are not part of this run.
        let slots = ResultSlots(count: files.count)
        let reader = self.reader
        let urls = files.map(\.url)
        DispatchQueue.concurrentPerform(iterations: options.concurrency) { _ in
            while let i = slots.take() {
                if shouldStop() { slots.cancel(); return }
                switch reader.windowFit(frameAt: urls[i]) {
                case .unsupported:
                    slots.set(i, .unsupported)
                case let fit:
                    if let read = try? reader.read(frameAt: urls[i]) {
                        slots.set(i, .read(read, fit))
                    } else {
                        slots.set(i, .failed)
                    }
                }
            }
        }
        if slots.wasCancelled || shouldStop() { return .cancelled }

        var frames: [ReadFrame] = []
        var unsupported = 0
        var failed = 0
        var verified = true
        /// Screenshots that were not read stay for good.
        var unread: [KeyFrameRow] = []
        for (i, item) in slots.all.enumerated() {
            switch item {
            case .read(let read, let fit):
                frames.append(ReadFrame(at: files[i].at, url: files[i].url, read: read))
                if fit != .verified { verified = false }
            case .unsupported:
                unsupported += 1
                unread.append(KeyFrameRow(at: files[i].at, reason: "unread"))
            case .failed, .none:
                failed += 1
                unread.append(KeyFrameRow(at: files[i].at, reason: "unread"))
            }
        }
        // Too many failed reads: the result would be wrong. Write nothing.
        if failed * 5 > files.count {
            return .failed("화면 \(files.count)장 중 \(failed)장을 읽지 못해 판독을 끝내지 않았습니다")
        }

        let analyzedAt = now()
        let timeline = RoundTimeline(marks: try store.phaseMarks(matchId: matchId))
        // A match without any round has no names to check the screens against.
        let namesValid = timeline.namesValid && !timeline.rounds.isEmpty
        func row(state: String, frames: Int, hud: Int, mismatch: Int) -> ScreenAnalysisRow {
            ScreenAnalysisRow(
                matchId: matchId, analyzedAt: analyzedAt, readerVersion: reader.version, state: state, frames: frames,
                hudFrames: hud, stageMismatch: mismatch, verified: verified, matchEndedAt: endedAtStart ?? 0,
                lastFrameAt: files.last?.at ?? 0, cleanedAt: nil, namesValid: namesValid)
        }
        /// Writes after a last look at the stop request and at the match.
        func write(_ result: ScreenResult) throws -> Bool {
            if shouldStop() { return false }
            guard try viewable(matchId).ok, try store.match(id: matchId)?.endedAt == endedAtStart else { return false }
            try persist(store, result)
            return true
        }

        if frames.isEmpty {
            guard unsupported > 0 else { return .failed("읽을 수 있는 화면이 없습니다") }
            verified = false
            var result = ScreenResult(analysis: row(state: "unsupported", frames: unsupported, hud: 0, mismatch: 0))
            result.keyFrames = unread
            guard try write(result) else { return .cancelled }
            return .analyzed(AnalysisReport(
                state: "unsupported", frames: unsupported, hudFrames: 0, stageMismatch: 0, stageChecked: 0,
                verified: false, kept: unsupported, deleted: 0,
                notes: ["지원하지 않는 창 크기라 판독하지 않았습니다. 화면은 지우지 않습니다."]))
        }

        let hudFrames = frames.filter { $0.read.reading.level != nil }.count
        if hudFrames * 5 < frames.count {
            var result = ScreenResult(analysis: row(state: "no_hud", frames: frames.count, hud: hudFrames, mismatch: 0))
            result.keyFrames = unread
            guard try write(result) else { return .cancelled }
            return .analyzed(AnalysisReport(
                state: "no_hud", frames: frames.count, hudFrames: hudFrames, stageMismatch: 0, stageChecked: 0,
                verified: verified, kept: frames.count, deleted: 0,
                notes: ["화면에서 HUD를 찾지 못했습니다. 패치로 화면 배치가 바뀌었을 수 있습니다. 화면은 지우지 않습니다."]))
        }

        let output = ScreenInterpreter.interpret(frames: frames, timeline: timeline, reader: reader, shouldStop: shouldStop)
        if output.cancelled { return .cancelled }
        var result = ScreenResult(
            analysis: row(state: "done", frames: frames.count, hud: hudFrames, mismatch: output.stageMismatch))
        result.readings = output.readings
        result.offers = output.offers
        result.picks = output.picks
        result.keyFrames = output.keyFrames + unread
        guard try write(result) else { return .cancelled }

        var notes = output.notes
        if !verified { notes.append("이 창 크기는 정확도를 재지 않았습니다") }
        if !namesValid { notes.append("라운드 이름이 규칙과 맞지 않아 이 판의 화면은 정리하지 않습니다.") }
        if failed > 0 || unsupported > 0 { notes.append("읽지 못한 화면 \(failed + unsupported)장은 지우지 않습니다.") }
        return .analyzed(AnalysisReport(
            state: "done", frames: frames.count, hudFrames: hudFrames, stageMismatch: output.stageMismatch,
            stageChecked: output.stageChecked, verified: verified, kept: Set(result.keyFrames.map(\.at)).count,
            deleted: 0, notes: notes))
    }

    // MARK: Traits

    /// Reads the trait panel of the `planning` key frames of a finished analysis. It also works for a
    /// cleaned match. It deletes no file and changes nothing but the trait rows.
    public func readTraits(matchId: String, shouldStop: @escaping @Sendable () -> Bool = { false }) -> TraitOutcome {
        do {
            return try runTraits(matchId: matchId, shouldStop: shouldStop)
        } catch {
            return .failed("\(error)")
        }
    }

    private func runTraits(matchId: String, shouldStop: @escaping @Sendable () -> Bool) throws -> TraitOutcome {
        guard CaptureRules.isSafeMatchId(matchId), try viewable(matchId).ok,
              let analysis = try store.screenAnalysis(matchId: matchId), analysis.state == "done"
        else { return .notDue }
        let dir = CaptureRules.framesDirectory(dataDir: store.dataDir, matchId: matchId)
        func write(_ rows: [(at: Int64, row: TraitRow)], frames: Int) throws -> TraitOutcome {
            if shouldStop() { return .cancelled }
            guard try viewable(matchId).ok,
                  try store.writeTraits(
                    matchId: matchId, analyzedAt: analysis.analyzedAt, version: TraitRules.version, rows: rows)
            else { return .notDue }
            return .read(frames: frames)
        }
        var dirStat = stat()
        if lstat(dir.path, &dirStat) != 0 {
            // No folder at all: nothing to read. Write the empty scan, so that it is not tried again.
            return errno == ENOENT ? try write([], frames: 0) : .notDue
        }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR else { return .notDue }

        let lockFd = open(dir.appendingPathComponent(".lock").path, O_RDWR | O_CREAT, 0o600)
        guard lockFd >= 0 else { return .failed("잠금 파일을 만들 수 없습니다") }
        defer { close(lockFd) }
        if flock(lockFd, LOCK_EX | LOCK_NB) != 0 { return .locked }

        let planning = Set(try store.keyFrames(matchId: matchId).filter { $0.reason == "planning" }.map(\.at))
        let files = Self.listFrames(in: dir).filter { planning.contains($0.at) }
        let slots = TraitSlots(count: files.count)
        let reader = self.reader
        let urls = files.map(\.url)
        DispatchQueue.concurrentPerform(iterations: options.concurrency) { _ in
            while let i = slots.take() {
                if shouldStop() { slots.cancel(); return }
                if reader.windowFit(frameAt: urls[i]) == .unsupported {
                    slots.set(i, .skipped)
                } else {
                    // Only a thrown error is a failure. A nil answer is a panel that is not visible.
                    do {
                        slots.set(i, .read(try reader.traits(frameAt: urls[i])))
                    } catch {
                        slots.set(i, .failed)
                    }
                }
            }
        }
        if slots.wasCancelled || shouldStop() { return .cancelled }

        var panels: [(at: Int64, rows: [TraitRow])] = []
        var visible = 0, failed = 0, tried = 0
        for (i, item) in slots.all.enumerated() {
            switch item {
            case .read(let panel):
                tried += 1
                if let panel {
                    visible += 1
                    panels.append((files[i].at, panel))
                }
            case .failed, .none:
                tried += 1
                failed += 1
            case .skipped: break
            }
        }
        if tried > 0, failed == tried { return .failed("화면 \(tried)장을 모두 읽지 못했습니다") }
        let settled = TraitRules.settleNames(panels.map(\.rows))
        var rows: [(at: Int64, row: TraitRow)] = []
        for (n, panel) in panels.enumerated() { rows += settled[n].map { (panel.at, $0) } }
        return try write(rows, frames: visible)
    }

    // MARK: Placement

    /// Reads the units of the `planning` key frames of a finished analysis, like `readTraits`: it also works
    /// for a cleaned match, deletes no file and changes nothing but the placement rows. Names come from the
    /// snapshot of the round, see `BoardRules.names`.
    public func readPlacement(matchId: String, shouldStop: @escaping @Sendable () -> Bool = { false }) -> PlacementOutcome {
        do {
            return try runPlacement(matchId: matchId, shouldStop: shouldStop)
        } catch {
            return .failed("\(error)")
        }
    }

    private func runPlacement(matchId: String, shouldStop: @escaping @Sendable () -> Bool) throws -> PlacementOutcome {
        guard CaptureRules.isSafeMatchId(matchId), try viewable(matchId).ok,
              let analysis = try store.screenAnalysis(matchId: matchId), analysis.state == "done"
        else { return .notDue }
        let dir = CaptureRules.framesDirectory(dataDir: store.dataDir, matchId: matchId)
        func write(_ rows: [(at: Int64, row: PlacementRow)], frames: Int) throws -> PlacementOutcome {
            if shouldStop() { return .cancelled }
            guard try viewable(matchId).ok,
                  try store.writePlacement(
                    matchId: matchId, analyzedAt: analysis.analyzedAt, version: BoardRules.version, rows: rows)
            else { return .notDue }
            return .read(frames: frames)
        }
        var dirStat = stat()
        if lstat(dir.path, &dirStat) != 0 {
            // No folder at all: nothing to read. Write the empty scan, so that it is not tried again.
            return errno == ENOENT ? try write([], frames: 0) : .notDue
        }
        guard (dirStat.st_mode & S_IFMT) == S_IFDIR else { return .notDue }

        let lockFd = open(dir.appendingPathComponent(".lock").path, O_RDWR | O_CREAT, 0o600)
        guard lockFd >= 0 else { return .failed("잠금 파일을 만들 수 없습니다") }
        defer { close(lockFd) }
        if flock(lockFd, LOCK_EX | LOCK_NB) != 0 { return .locked }

        let planning = Set(try store.keyFrames(matchId: matchId).filter { $0.reason == "planning" }.map(\.at))
        let files = Self.listFrames(in: dir).filter { planning.contains($0.at) }
        let slots = UnitSlots(count: files.count)
        let reader = self.reader
        let urls = files.map(\.url)
        DispatchQueue.concurrentPerform(iterations: options.concurrency) { _ in
            while let i = slots.take() {
                if shouldStop() { slots.cancel(); return }
                if reader.windowFit(frameAt: urls[i]) == .unsupported {
                    slots.set(i, .skipped)
                } else {
                    // Only a thrown error is a failure. A nil answer is a board that is not visible.
                    do {
                        slots.set(i, .read(try reader.units(frameAt: urls[i])))
                    } catch {
                        slots.set(i, .failed)
                    }
                }
            }
        }
        if slots.wasCancelled || shouldStop() { return .cancelled }

        var seen: [(at: Int64, units: [PlacedUnit])] = []
        var failed = 0, tried = 0
        for (i, item) in slots.all.enumerated() {
            switch item {
            case .read(let bars):
                tried += 1
                if let bars { seen.append((files[i].at, BoardRules.place(bars))) }
            case .failed, .none:
                tried += 1
                failed += 1
            case .skipped: break
            }
        }
        if tried > 0, failed == tried { return .failed("화면 \(tried)장을 모두 읽지 못했습니다") }

        // The board of the round's snapshot for each frame. Without my account there are cells only.
        var boards: [Int64: [BoardPiece]] = [:]
        if storesNames, case .found(let me) = try store.findMe() {
            boards = try store.planningBoards(matchId: matchId, mePUUID: me)
        }
        let marks = RoundTimeline(marks: try store.phaseMarks(matchId: matchId)).planningMarks
        let frames = seen.map { frame -> SolverFrame in
            let mark = marks.filter { $0 >= frame.at && $0 - frame.at <= ScreenInterpreter.planningKeepMs }.min()
            let board = mark.flatMap { boards[$0] } ?? []
            return SolverFrame(units: frame.units.filter { $0.area == .board }, board: board)
        }
        if shouldStop() { return .cancelled }
        let names = storesNames ? BoardRules.names(frames) : frames.map { [UnitName?](repeating: nil, count: $0.units.count) }

        var rows: [(at: Int64, row: PlacementRow)] = []
        for (n, frame) in seen.enumerated() {
            var boardIndex = 0
            for unit in frame.units {
                var row = PlacementRow(area: unit.area, row: unit.row, col: unit.col)
                if unit.area == .board {
                    if let found = names[n][boardIndex] {
                        row.name = found.name
                        row.star = found.star
                    }
                    boardIndex += 1
                }
                rows.append((frame.at, row))
            }
        }
        return try write(rows, frames: seen.count)
    }

    // MARK: Cleanup

    /// Deletes the screenshots of an analyzed match that are not key frames.
    /// Every condition is checked again in the database right before the deletion:
    /// state `done`, not kept, valid names, the match ended 60 minutes ago or more at the time the
    /// analysis saw, no newer screenshot, no match running, and no `--keep-frames`.
    /// The start of the cleanup is committed first, so a stopped cleanup can go on later.
    public func cleanup(matchId: String, isMatchRunning: () -> Bool = { false }) -> CleanupOutcome {
        guard !options.keepFrames, CaptureRules.isSafeMatchId(matchId),
              !CaptureRules.isKept(dataDir: store.dataDir, matchId: matchId)
        else { return .notDue }
        do {
            guard let row = try store.cleanupCandidate(matchId: matchId, now: now()), !isMatchRunning() else {
                return .notDue
            }
            let dir = CaptureRules.framesDirectory(dataDir: store.dataDir, matchId: matchId)
            var dirStat = stat()
            guard lstat(dir.path, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else { return .notDue }
            let lockFd = open(dir.appendingPathComponent(".lock").path, O_RDWR | O_CREAT, 0o600)
            guard lockFd >= 0 else { return .notDue }
            defer { close(lockFd) }
            guard flock(lockFd, LOCK_EX | LOCK_NB) == 0 else { return .notDue }

            let files = Self.listFrames(in: dir)
            // A newer screenshot means the match went on: it needs a new analysis first.
            if let newest = files.last, newest.at > row.lastFrameAt { return .notDue }
            if row.cleanedAt == nil { try store.markCleaned(matchId: matchId, at: now()) }
            // Look again, now that the start is committed.
            guard let again = try store.cleanupCandidate(matchId: matchId, now: now()),
                  again.matchEndedAt == row.matchEndedAt, !isMatchRunning(),
                  !CaptureRules.isKept(dataDir: store.dataDir, matchId: matchId)
            else { return .notDue }
            let keep = Set(try store.keyFrames(matchId: matchId).map(\.at))
            let drop = files.filter { $0.at <= again.lastFrameAt && !keep.contains($0.at) }.map(\.url)
            let deleted = FrameCleanup.remove(drop, in: dir)
            return .cleaned(deleted: deleted, kept: files.count - deleted)
        } catch {
            return .notDue
        }
    }
}

// MARK: - Stop flag, process check

public final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public func set() { lock.lock(); value = true; lock.unlock() }
    public var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

// MARK: - Gate of the `analyze` command

/// Decides whether `analyze` may run. Pure: the facts come in as arguments.
public enum AnalyzeGate {
    public static let tftExecutable = "TFTClient-Mac-Shipping"

    public enum Refusal: Equatable, Sendable {
        /// `watch` runs and a match is open.
        case matchRunning
        /// No `watch`, but TFT is on: the log of a match in progress may not be followed.
        case tftRunning

        public var message: String {
            switch self {
            case .matchRunning: return "진행 중인 판이 있고 watch가 실행 중이라 판독하지 않습니다."
            case .tftRunning: return "TFT가 켜져 있습니다. watch를 켜거나 TFT를 끈 뒤 실행하세요"
            }
        }
    }

    /// - With a `watch` (its lock is held), an open match row means a match in progress.
    /// - Without a `watch`, rows say nothing. Only a running TFT stops `analyze`.
    public static func refusal(
        watchLockHeld: Bool, tftRunning: @autoclosure () -> Bool, hasOpenRow: @autoclosure () -> Bool
    ) -> Refusal? {
        if watchLockHeld { return hasOpenRow() ? .matchRunning : nil }
        return tftRunning() ? .tftRunning : nil
    }
}

// MARK: - Worker

/// Analyzes finished matches on its own thread and its own database connection, and cleans up old
/// screenshots now and then. It never works while a match runs and stops at the next screenshot when
/// one starts.
public final class AnalysisWorker: @unchecked Sendable {
    private let dataDir: URL
    private let live: LiveStateBox
    private let stop: StopFlag
    private let keepFrames: Bool
    private let reader: FrameReader
    private let say: @Sendable (String) -> Void
    private let now: @Sendable () -> Int64
    private let poll: TimeInterval
    private let sweepEvery: TimeInterval
    private let lock = NSLock()
    private var queue: [String] = []
    private let finished = DispatchSemaphore(value: 0)

    public init(
        dataDir: URL, live: LiveStateBox, stop: StopFlag, keepFrames: Bool, reader: FrameReader = HUDReader(),
        poll: TimeInterval = 0.2, sweepEvery: TimeInterval = 60,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        say: @escaping @Sendable (String) -> Void
    ) {
        self.dataDir = dataDir
        self.live = live
        self.stop = stop
        self.keepFrames = keepFrames
        self.reader = reader
        self.say = say
        self.now = now
        self.poll = poll
        self.sweepEvery = sweepEvery
    }

    public func enqueue(_ id: String) {
        lock.lock()
        if !queue.contains(id) { queue.append(id) }
        lock.unlock()
    }

    public var pending: [String] { lock.lock(); defer { lock.unlock() }; return queue }

    private func finish(_ id: String) {
        lock.lock(); queue.removeAll { $0 == id }; lock.unlock()
    }

    public func start() {
        let thread = Thread { [self] in
            run()
            finished.signal()
        }
        thread.qualityOfService = .utility
        thread.name = "tft-recorder.analysis"
        thread.start()
    }

    /// Waits for the thread after `stop` is set.
    public func join(timeout: TimeInterval) {
        _ = finished.wait(timeout: .now() + timeout)
    }

    public static func describe(_ id: String, _ outcome: AnalysisOutcome) -> [String] {
        switch outcome {
        case .analyzed(let r):
            return ["화면 판독 끝: \(id) (\(r.frames)장, 중요 화면 \(r.kept)장)"] + r.notes
        case .refused(let message): return [message]
        case .locked: return ["다른 프로세스가 같은 판을 판독하고 있습니다: \(id)"]
        case .alreadyCleaned: return ["이미 화면을 정리한 판입니다: \(id)"]
        case .noFrames: return ["저장된 화면이 없습니다: \(id)"]
        case .cancelled: return ["화면 판독을 멈췄습니다: \(id)"]
        case .failed(let message): return ["화면 판독 실패: \(id) (\(message))"]
        }
    }

    private func run() {
        guard let store = try? Store(dataDir: dataDir, durable: true) else { return }
        defer { store.closeDatabase() }
        let analyzer = ScreenAnalyzer(store: store, reader: reader, options: AnalyzerOptions(keepFrames: keepFrames))
        analyzer.now = now
        let live = self.live, stop = self.stop
        var lastSweep: TimeInterval = -.infinity
        while !stop.isSet {
            // No work while a match runs.
            if live.value.matchId != nil {
                Thread.sleep(forTimeInterval: poll)
                continue
            }
            lock.lock()
            let id = queue.first
            lock.unlock()
            if let id {
                let dir = CaptureRules.framesDirectory(dataDir: dataDir, matchId: id)
                if ScreenAnalyzer.listFrames(in: dir).isEmpty {
                    finish(id)
                    continue
                }
                say("화면 판독 중: \(id)")
                let outcome = analyzer.analyze(matchId: id) { stop.isSet || live.value.matchId != nil }
                if outcome == .cancelled {
                    // A new match started or the user stopped. The next run starts from the first screenshot.
                    if !stop.isSet { say("새 판이 시작되어 화면 판독을 멈췄습니다: \(id)") }
                    continue
                }
                for line in Self.describe(id, outcome) { say(line) }
                if case .analyzed(let report) = outcome, report.state == "done" {
                    readTraits(analyzer, id)
                    readPlacement(analyzer, id)
                }
                finish(id)
                continue
            }
            if Date().timeIntervalSinceReferenceDate - lastSweep >= sweepEvery {
                lastSweep = Date().timeIntervalSinceReferenceDate
                sweep(analyzer, store)
            }
            Thread.sleep(forTimeInterval: poll)
        }
    }

    /// Queues viewable matches whose analysis is missing or out of date. Each screenshot set (newest
    /// screenshot and count) is queued once per run, so a match that cannot be read is not tried again
    /// and again.
    private func queueStale(_ analyzer: ScreenAnalyzer, _ store: Store) {
        guard let matches = try? store.listMatches() else { return }
        for m in matches where !stop.isSet {
            let dir = CaptureRules.framesDirectory(dataDir: dataDir, matchId: m.id)
            let files = ScreenAnalyzer.listFrames(in: dir)
            guard let last = files.last, analyzer.needsAnalysis(matchId: m.id) else { continue }
            guard case .ok? = try? store.resolveShow(m.id, now: now()) else { continue }
            let key = FrameSet(lastAt: last.at, count: files.count)
            if queued[m.id] == key { continue }
            queued[m.id] = key
            enqueue(m.id)
        }
    }

    private struct FrameSet: Equatable { var lastAt: Int64; var count: Int }
    private var queued: [String: FrameSet] = [:]

    /// Matches whose trait reading failed. They are not tried again in this run.
    private var traitFailed = Set<String>()

    private func readTraits(_ analyzer: ScreenAnalyzer, _ id: String) {
        let live = self.live, stop = self.stop
        switch analyzer.readTraits(matchId: id, shouldStop: { stop.isSet || live.value.matchId != nil }) {
        case .read(let frames): if frames > 0 { say("시너지 판독: \(id) (\(frames)장)") }
        case .failed(let message):
            traitFailed.insert(id)
            say("시너지 판독 실패: \(id) (\(message))")
        case .notDue, .locked, .cancelled: break
        }
    }

    /// Matches whose placement reading failed. They are not tried again in this run.
    private var placementFailed = Set<String>()

    private func readPlacement(_ analyzer: ScreenAnalyzer, _ id: String) {
        let live = self.live, stop = self.stop
        switch analyzer.readPlacement(matchId: id, shouldStop: { stop.isSet || live.value.matchId != nil }) {
        case .read(let frames): if frames > 0 { say("배치 판독: \(id) (\(frames)장)") }
        case .failed(let message):
            placementFailed.insert(id)
            say("배치 판독 실패: \(id) (\(message))")
        case .notDue, .locked, .cancelled: break
        }
    }

    private func sweep(_ analyzer: ScreenAnalyzer, _ store: Store) {
        queueStale(analyzer, store)
        for id in (try? store.traitsPending()) ?? [] where !traitFailed.contains(id) {
            if stop.isSet || live.value.matchId != nil { return }
            readTraits(analyzer, id)
        }
        for id in (try? store.placementPending()) ?? [] where !placementFailed.contains(id) {
            if stop.isSet || live.value.matchId != nil { return }
            readPlacement(analyzer, id)
        }
        guard let ids = try? store.cleanupPending() else { return }
        for id in ids where !stop.isSet {
            if case .cleaned(let deleted, let kept) = analyzer.cleanup(
                matchId: id, isMatchRunning: { live.value.matchId != nil }), deleted > 0
            {
                say("화면 정리: \(id) (지운 화면 \(deleted)장, 남긴 화면 \(kept)장)")
            }
        }
    }
}
