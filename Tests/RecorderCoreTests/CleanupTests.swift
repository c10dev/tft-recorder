import Foundation
import XCTest
@testable import RecorderCore

/// Tests of the late cleanup, the reanalysis and the worker. They use the fixtures of `AnalyzerTests`.
extension AnalyzerTests {
    /// `ended_at` of the match that `makeMatch` builds.
    var endedAt: Int64 { end(22) + 1000 }
    var hour: Int64 { 3_600_000 }

    func plainFrames(_ reader: FakeReader, count: Int, from first: Int64, level: Int = 3) throws {
        for k in 0..<count {
            try addFrame(reader, at: first + Int64(k) * 1000, HUDReading(level: level, gold: 10 + k % 7))
        }
    }

    // MARK: G1 (a): reanalysis after a reconnect

    func testAnalysisNeverDeletesAndReconnectGrowsTheResult() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try plainFrames(reader, count: 100, from: prep(3, 0))
        let a = analyzer(store, reader)
        a.now = { self.endedAt + 5000 }
        guard case .analyzed(let first) = a.analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(first.frames, 100)
        XCTAssertEqual(existingFrames().count, 100, "the analysis itself deletes nothing")
        XCTAssertFalse(a.needsAnalysis(matchId: matchId))

        for extra in [60, 200] {
            // The player reconnects: the match goes on and ends later. New screenshots appear.
            let resumedAt = (try XCTUnwrap(try store.match(id: matchId)?.endedAt)) + 30_000
            try store.addEvent(matchId: matchId, at: resumedAt, kind: "phase", subject: "planning")
            XCTAssertNil(try store.match(id: matchId)?.endedAt)
            let before = existingFrames().count
            try plainFrames(reader, count: extra, from: prep(3, 0) + 1_000_000 + Int64(before) * 1000)
            let newEnd = resumedAt + 20_000
            try store.endMatch(id: matchId, at: newEnd, reason: "left")
            XCTAssertTrue(a.needsAnalysis(matchId: matchId))
            guard case .analyzed(let again) = a.analyze(matchId: matchId) else { return XCTFail() }
            XCTAssertEqual(again.frames, before + extra, "all original screenshots are read again")
            let row = try XCTUnwrap(try store.screenAnalysis(matchId: matchId))
            XCTAssertEqual(row.frames, before + extra)
            XCTAssertEqual(row.matchEndedAt, newEnd)
            XCTAssertEqual(row.lastFrameAt, ScreenAnalyzer.listFrames(in: framesDir).last?.at)
            XCTAssertEqual(existingFrames().count, before + extra)
            XCTAssertFalse(a.needsAnalysis(matchId: matchId))
        }
    }

    // MARK: G1 (b): 59 and 61 minutes

    func analyzedMatch(frames: Int = 30) throws -> (Store, FakeReader, ScreenAnalyzer) {
        let store = try makeMatch2()
        let reader = FakeReader()
        for k in 0..<frames {
            try addFrame(reader, at: prep(3, Int64(k) * 2000), HUDReading(level: k < frames / 2 ? 3 : 4, gold: 10 + k))
        }
        let a = analyzer(store, reader)
        a.now = { self.endedAt + 5000 }
        guard case .analyzed = a.analyze(matchId: matchId) else { XCTFail(); return (store, reader, a) }
        return (store, reader, a)
    }

    func testCleanupWaitsSixtyMinutes() throws {
        let (store, _, a) = try analyzedMatch()
        let all = existingFrames()
        a.now = { self.endedAt + 59 * 60_000 }
        XCTAssertEqual(a.cleanup(matchId: matchId), .notDue)
        XCTAssertEqual(existingFrames(), all, "nothing deleted at 59 minutes")
        XCTAssertNil(try store.screenAnalysis(matchId: matchId)?.cleanedAt)

        a.now = { self.endedAt + 61 * 60_000 }
        // The foreign files stay.
        let outside = tmp.appendingPathComponent("outside.heic")
        try Data("secret".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: framesDir.appendingPathComponent("1796702377790.heic"), withDestinationURL: outside)
        for foreign in ["12345.heic", "notes.txt"] { try Data("keep".utf8).write(to: framesDir.appendingPathComponent(foreign)) }
        guard case .cleaned(let deleted, _) = a.cleanup(matchId: matchId) else { return XCTFail() }
        let keys = Set(try store.keyFrames(matchId: matchId).map { "\($0.at).heic" })
        XCTAssertFalse(keys.isEmpty)
        XCTAssertEqual(existingFrames().subtracting(["1796702377790.heic"]), keys, "only the key frames are left")
        XCTAssertEqual(deleted, all.count - keys.count)
        for foreign in ["12345.heic", "notes.txt", "1796702377790.heic", ".lock"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: framesDir.appendingPathComponent(foreign).path), foreign)
        }
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "secret")
        XCTAssertNotNil(try store.screenAnalysis(matchId: matchId)?.cleanedAt)
    }

    func testCleanupConditions() throws {
        let (store, reader, a) = try analyzedMatch()
        let all = existingFrames()
        a.now = { self.endedAt + 61 * 60_000 }
        XCTAssertEqual(a.cleanup(matchId: matchId, isMatchRunning: { true }), .notDue, "a match runs")
        // A newer screenshot: the match went on.
        try addFrame(reader, at: prep(3, 500_000))
        XCTAssertEqual(a.cleanup(matchId: matchId), .notDue)
        XCTAssertEqual(existingFrames().count, all.count + 1)
        try FileManager.default.removeItem(at: framesDir.appendingPathComponent("\(prep(3, 500_000)).heic"))
        // The end time changed after the analysis: it must be analyzed again.
        try store.addEvent(matchId: matchId, at: endedAt + 1000, kind: "phase", subject: "planning")
        try store.endMatch(id: matchId, at: endedAt + 2000, reason: "left")
        XCTAssertEqual(a.cleanup(matchId: matchId), .notDue)
        XCTAssertEqual(existingFrames(), all)
        // A kept match.
        guard case .analyzed = a.analyze(matchId: matchId) else { return XCTFail() }
        CaptureRules.markKept(dataDir: tmp.appendingPathComponent("data"), matchId: matchId)
        XCTAssertEqual(a.cleanup(matchId: matchId), .notDue)
        // A run with `--keep-frames` never cleans.
        let keeper = analyzer(store, reader, keep: true)
        keeper.now = { self.endedAt + 99 * self.hour }
        XCTAssertEqual(keeper.cleanup(matchId: matchId), .notDue)
        XCTAssertEqual(existingFrames(), all)
    }

    func testKeepFramesLeavesAMarkerFirstAndCleanupSeesIt() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try plainFrames(reader, count: 6, from: prep(3, 0))
        _ = analyzer(store, reader, keep: true).analyze(matchId: matchId)
        let marker = framesDir.appendingPathComponent(".keep")
        var st = stat()
        XCTAssertEqual(lstat(marker.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        XCTAssertEqual(st.st_size, 0)
        // A later run without the flag does not remove it.
        let a = analyzer(store, reader)
        _ = a.analyze(matchId: matchId)
        a.now = { self.endedAt + 99 * self.hour }
        XCTAssertEqual(a.cleanup(matchId: matchId), .notDue)
        XCTAssertEqual(existingFrames().count, 6)
    }

    func testKeepMarkerCountsEvenWhenTheAnalysisFails() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        for k in 0..<4 { FileManager.default.createFile(atPath: { try? FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true); return framesDir.appendingPathComponent("\(prep(3, Int64(k) * 1000)).heic").path }(), contents: Data("x".utf8)) }
        guard case .failed = analyzer(store, reader, keep: true).analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertTrue(CaptureRules.isKept(dataDir: tmp.appendingPathComponent("data"), matchId: matchId))
    }

    func testAMarkerThatAppearsBeforeTheDeletionStopsTheCleanup() throws {
        let (_, _, a) = try analyzedMatch()
        let all = existingFrames()
        a.now = { self.endedAt + 61 * 60_000 }
        // The marker appears while the cleanup checks whether a match runs: the second look sees it.
        var calls = 0
        let outcome = a.cleanup(matchId: matchId, isMatchRunning: {
            calls += 1
            if calls == 2 { CaptureRules.markKept(dataDir: self.tmp.appendingPathComponent("data"), matchId: self.matchId) }
            return false
        })
        XCTAssertEqual(outcome, .notDue)
        XCTAssertEqual(existingFrames(), all)
    }

    func testCaptureWithKeepFramesMarksTheMatchFolder() throws {
        let c = ImageTools.canvas(16, 16)
        let image = try XCTUnwrap(c.makeImage())
        let data = tmp.appendingPathComponent("data")
        _ = WindowCapture(dataDir: data, keepFrames: true).save(image, matchId: "77", requestedAt: Date())
        XCTAssertTrue(CaptureRules.isKept(dataDir: data, matchId: "77"))
        _ = WindowCapture(dataDir: data).save(image, matchId: "78", requestedAt: Date())
        XCTAssertFalse(CaptureRules.isKept(dataDir: data, matchId: "78"))
    }

    // MARK: G1 (c): a cleanup that stopped goes on

    func testStoppedCleanupGoesOnAndACleanedMatchIsNotAnalyzedAgain() throws {
        let (store, _, a) = try analyzedMatch()
        a.now = { self.endedAt + 61 * 60_000 }
        // The process died after the commit and after some deletions.
        try store.markCleaned(matchId: matchId, at: a.now())
        let keys = Set(try store.keyFrames(matchId: matchId).map { "\($0.at).heic" })
        let doomed = existingFrames().subtracting(keys).sorted()
        for name in doomed.prefix(3) { try FileManager.default.removeItem(at: framesDir.appendingPathComponent(name)) }
        XCTAssertGreaterThan(existingFrames().count, keys.count)
        guard case .cleaned = a.cleanup(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(existingFrames(), keys)

        let before = try dump(store)
        XCTAssertEqual(a.analyze(matchId: matchId), .alreadyCleaned)
        XCTAssertEqual(try dump(store), before, "the result stays")
        XCTAssertFalse(a.needsAnalysis(matchId: matchId))
        XCTAssertThrowsError(try store.writeScreenResult(ScreenResult(analysis: try XCTUnwrap(try store.screenAnalysis(matchId: matchId)))))
    }

    // MARK: G1 (d): mixed sizes

    func testScreensOfAnUnsupportedSizeAreKeptWhenTheRestIsCleaned() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        for k in 0..<10 { try addFrame(reader, at: prep(3, Int64(k) * 2000), HUDReading(level: 3, gold: 10 + k)) }
        let odd = try addFrame(reader, at: prep(3, 30_000), HUDReading(level: 3))
        reader.setFit(odd, .unsupported)
        let broken = "\(prep(3, 32_000)).heic"  // no answer: the reader throws
        FileManager.default.createFile(atPath: framesDir.appendingPathComponent(broken).path, contents: Data("x".utf8))
        let a = analyzer(store, reader)
        a.now = { self.endedAt + 5000 }
        guard case .analyzed(let report) = a.analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(report.state, "done")
        XCTAssertEqual(report.frames, 10)
        let keys = try store.keyFrames(matchId: matchId)
        XCTAssertTrue(keys.contains(KeyFrameRow(at: prep(3, 30_000), reason: "unread")))
        XCTAssertTrue(keys.contains(KeyFrameRow(at: prep(3, 32_000), reason: "unread")))
        a.now = { self.endedAt + 61 * 60_000 }
        guard case .cleaned = a.cleanup(matchId: matchId) else { return XCTFail() }
        XCTAssertTrue(existingFrames().isSuperset(of: [odd, broken]))
    }

    func testMostlyUnreadableScreensDoNotMakeADoneAnalysis() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try plainFrames(reader, count: 3, from: prep(3, 0))
        for k in 0..<2 { FileManager.default.createFile(atPath: framesDir.appendingPathComponent("\(prep(3, 10_000 + Int64(k))).heic").path, contents: Data("x".utf8)) }
        guard case .failed = analyzer(store, reader).analyze(matchId: matchId) else { return XCTFail("2 of 5 failed: 40 percent") }
        XCTAssertNil(try store.screenAnalysis(matchId: matchId))
        XCTAssertEqual(existingFrames().count, 5)
        // One in five is allowed.
        let ok = try makeStore2(id: "600")
        let reader2 = FakeReader()
        let dir = tmp.appendingPathComponent("data/frames/600")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for k in 0..<5 {
            let name = "\(prep(3, Int64(k) * 1000)).heic"
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data("x".utf8))
            if k > 0 { reader2.set(name, FrameRead(reading: HUDReading(level: 3))) }
        }
        guard case .analyzed(let r) = analyzer(ok, reader2).analyze(matchId: "600") else { return XCTFail() }
        XCTAssertEqual(r.state, "done")
    }

    // MARK: G4 (e): stop during interpret, match resumed during the run

    func testStopDuringInterpretWritesNothing() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try plainFrames(reader, count: 10, from: prep(3, 0))
        let calls = Calls()
        // 10 calls while reading, 1 after reading, then the interpreter asks once per screenshot.
        let outcome = analyzer(store, reader).analyze(matchId: matchId) { calls.next() > 14 }
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertNil(try store.screenAnalysis(matchId: matchId))
        XCTAssertEqual(try store.readings(matchId: matchId), [])
        XCTAssertEqual(existingFrames().count, 10)
    }

    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
    }

    func testAMatchThatResumesDuringTheRunIsNotWritten() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        let names = try (0..<6).map { try addFrame(reader, at: prep(3, Int64($0) * 1000), HUDReading(level: 3)) }
        let other = try makeStore2ConnectionToSameData()
        reader.setHook(names[5]) {
            // The player reconnects: an event after the end opens the match again.
            try? other.addEvent(matchId: self.matchId, at: self.endedAt + 500, kind: "phase", subject: "planning")
        }
        let outcome = analyzer(store, reader).analyze(matchId: matchId)
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertNil(try store.screenAnalysis(matchId: matchId))
        XCTAssertEqual(existingFrames().count, 6)
    }

    func makeStore2ConnectionToSameData() throws -> Store { try Store(dataDir: tmp.appendingPathComponent("data")) }

    // MARK: G5: names that are not valid

    func testInvalidRoundNamesKeepTheScreens() throws {
        let store = try makeStore()
        try store.beginMatch(id: matchId, at: base)
        try store.addEvent(matchId: matchId, at: end(1), kind: "phase", subject: "draft")
        try store.addEvent(matchId: matchId, at: end(2), kind: "phase", subject: "draft")
        try store.endMatch(id: matchId, at: end(3), reason: "left")
        let reader = FakeReader()
        try plainFrames(reader, count: 6, from: end(2) + 1000)
        let a = analyzer(store, reader)
        a.now = { self.end(3) + 5000 }
        guard case .analyzed(let report) = a.analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertTrue(report.notes.contains { $0.contains("정리하지 않습니다") })
        XCTAssertEqual(try store.screenAnalysis(matchId: matchId)?.namesValid, false)
        a.now = { self.end(3) + 99 * self.hour }
        XCTAssertEqual(a.cleanup(matchId: matchId), .notDue)
        XCTAssertEqual(existingFrames().count, 6)
        // A pick set by hand is shown without a round.
        try store.setManualPick(matchId: matchId, pickNo: 1, name: "복제")
        let shown = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        XCTAssertEqual(shown.unplacedPicks, [PickRow(pickNo: 1, name: "복제", source: "manual", score: nil)])
    }

    // MARK: G6, G8, G9

    func testTheFirstReadingOfEachRoundIsStoredEvenIfTheValueIsTheSame() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        for n in [2, 3, 4] {
            for k in 0..<3 { try addFrame(reader, at: prep(n, 5000 + Int64(k) * 2000), HUDReading(level: 3, xp: "2/6", gold: 50)) }
        }
        _ = analyzer(store, reader).analyze(matchId: matchId)
        let rows = try store.readings(matchId: matchId)
        XCTAssertEqual(rows.filter { $0.kind == "gold" }.map(\.at), [prep(2, 5000), prep(3, 5000), prep(4, 5000)])
        XCTAssertEqual(rows.filter { $0.kind == "level" }.count, 3)
        XCTAssertEqual(rows.filter { $0.kind == "xp" }.count, 3)
        let report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        XCTAssertNil(report.rounds.first { $0.ordinal == 1 }?.screen?.goldStart, "no reading, no line")
        XCTAssertEqual(report.rounds.first { $0.ordinal == 3 }?.screen?.goldStart, 50)
    }

    func testExperienceNeedsALevelAndDoesNotDropInsideALevel() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        let readings = [
            HUDReading(level: 3, xp: "2/6"), HUDReading(level: 3, xp: "2/6"), HUDReading(level: 3, xp: "1/6"),
            HUDReading(level: nil, xp: "5/6"), HUDReading(level: 3, xp: "4/6"), HUDReading(level: 3, xp: "4/6"),
        ]
        for (i, r) in readings.enumerated() { try addFrame(reader, at: prep(3, 5000 + Int64(i) * 2000), r) }
        _ = analyzer(store, reader).analyze(matchId: matchId)
        // 2/6 twice (the second repeats), 1/6 went down, 5/6 has no level, 4/6 is confirmed by the next 4/6.
        let xp = try store.readings(matchId: matchId).filter { $0.kind == "xp" }
        XCTAssertEqual(xp.map(\.value), ["2/6", "4/6"])
        XCTAssertEqual(xp.map(\.at), [prep(3, 5000), prep(3, 13_000)])
    }

    func testRisingExperienceNeedsTheNextReadingToAgree() {
        func frames(_ list: [(Int?, String?)]) -> ([ReadFrame], [Int?]) {
            let f = list.enumerated().map { i, v in
                ReadFrame(at: Int64(i), url: URL(fileURLWithPath: "/x"), read: FrameRead(reading: HUDReading(level: v.0, xp: v.1)))
            }
            return (f, list.map { $0.0 })
        }
        // A jump to 30 that the next reading does not follow is a misread.
        var (f, l) = frames([(3, "2/6"), (3, "30/6"), (3, "2/6"), (3, "3/6"), (3, "3/6")])
        XCTAssertEqual(ScreenInterpreter.confirmXP(f, levels: l), ["2/6", nil, "2/6", "3/6", "3/6"])
        // A level up: the value in the new level is confirmed by a reading of that level.
        (f, l) = frames([(3, "5/6"), (3, "5/6"), (4, "0/20"), (4, "1/20")])
        XCTAssertEqual(ScreenInterpreter.confirmXP(f, levels: l), ["5/6", "5/6", "0/20", nil])
        // A rising value at the end has no next reading.
        (f, l) = frames([(3, "1/6"), (3, "1/6"), (3, "2/6")])
        XCTAssertEqual(ScreenInterpreter.confirmXP(f, levels: l), ["1/6", "1/6", nil])
    }

    func testLevelRiseNeedsTwoReadingsAndIsDatedByTheFirst() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        // 9 is a single misread. 5 -> 6 is confirmed by two readings with a hidden screen between them.
        let levels: [Int?] = [5, 5, 9, 5, 6, nil, 6, 6, 12, 0]
        for (i, l) in levels.enumerated() { try addFrame(reader, at: prep(3, Int64(i) * 2000), HUDReading(level: l)) }
        guard case .analyzed = analyzer(store, reader).analyze(matchId: matchId) else { return XCTFail() }
        let rows = try store.readings(matchId: matchId).filter { $0.kind == "level" }
        XCTAssertEqual(rows.map(\.value), ["5", "6"])
        XCTAssertEqual(rows.map(\.at), [prep(3, 0), prep(3, 8000)])
        XCTAssertEqual(try store.keyFrames(matchId: matchId).filter { $0.reason == "level" }.map(\.at), [prep(3, 8000)])
    }

    func testLevelRiseNeedsAConfirmationAtTheEnd() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        for (i, l) in [5, 5, 6].enumerated() { try addFrame(reader, at: prep(3, Int64(i) * 2000), HUDReading(level: l)) }
        _ = analyzer(store, reader).analyze(matchId: matchId)
        XCTAssertEqual(try store.readings(matchId: matchId).filter { $0.kind == "level" }.map(\.value), ["5"])
    }

    // MARK: G10, direct checks

    func testCleanupOnlyRemovesPlainFramesDirectlyInTheFolder() throws {
        let dir = tmp.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let outside = tmp.appendingPathComponent("outside.txt")
        try Data("keep".utf8).write(to: outside)
        let plain = dir.appendingPathComponent("1796702377790.heic")
        try Data("x".utf8).write(to: plain)
        let link = dir.appendingPathComponent("1796702377791.heic")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let sub = dir.appendingPathComponent("1796702377792.heic")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("deep".utf8).write(to: sub.appendingPathComponent("1796702377793.heic"))
        let odd = dir.appendingPathComponent("1796702377794.png")
        try Data("x".utf8).write(to: odd)
        let elsewhere = tmp.appendingPathComponent("1796702377795.heic")
        try Data("x".utf8).write(to: elsewhere)
        let removed = FrameCleanup.remove([plain, link, sub, odd, elsewhere, dir.appendingPathComponent("../outside.txt")], in: dir)
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plain.path))
        for kept in [link, sub, odd, elsewhere, outside, sub.appendingPathComponent("1796702377793.heic")] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path), kept.lastPathComponent)
        }
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "keep")
    }

    // MARK: G12

    func testStalePartsAreRemovedAndNothingElse() throws {
        let data = tmp.appendingPathComponent("data")
        let dir = data.appendingPathComponent("frames/123")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["1796702377790.heic.part", "1796702377790.heic", "notes.txt", "17967023777.heic.part"] {
            try Data("x".utf8).write(to: dir.appendingPathComponent(name))
        }
        XCTAssertEqual(CaptureRules.removeStaleParts(dataDir: data), 1)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(left, ["1796702377790.heic", "notes.txt", "17967023777.heic.part"])
    }

    func testRunnerWaitsForACaptureInProgress() throws {
        let box = LiveStateBox()
        let started = DispatchSemaphore(value: 0)
        let runner = CaptureRunner(
            dataDir: tmp, live: box,
            capture: { _, _ in started.signal(); Thread.sleep(forTimeInterval: 0.6); return .noWindow },
            freeBytes: { _ in 100_000_000_000 }, notify: { _ in })
        runner.start()
        box.value = LiveState(matchId: "5", roundMarks: 0, lastPhase: nil)
        XCTAssertEqual(started.wait(timeout: .now() + 2), .success)
        let t = Date()
        XCTAssertTrue(runner.stopAndWait(timeout: 2))
        XCTAssertGreaterThan(Date().timeIntervalSince(t), 0.3, "it waited for the capture")
    }

    func testProcessCheckReadsNamesOnly() {
        XCTAssertTrue(ProcessCheck.isRunning(executableName: Bundle.main.executableURL?.lastPathComponent ?? "xctest"))
        XCTAssertFalse(ProcessCheck.isRunning(executableName: "no-such-process-name-for-tft-recorder"))
    }

    // MARK: (f) worker

    func testWorkerWaitsForTheMatchToEndStopsWhenOneStartsAndCleansLater() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try plainFrames(reader, count: 12, from: prep(3, 0))
        let live = LiveStateBox()
        let stop = StopFlag()
        let clock = ClockBox(endedAt + 5000)
        let said = Said()
        live.value = LiveState(matchId: "999", roundMarks: 3, lastPhase: .combat)  // a match runs
        let worker = AnalysisWorker(
            dataDir: tmp.appendingPathComponent("data"), live: live, stop: stop, keepFrames: false, reader: reader,
            poll: 0.02, sweepEvery: 0.05, now: { clock.value }, say: { said.add($0) })
        worker.enqueue(matchId)
        worker.start()
        defer { stop.set(); worker.join(timeout: 5) }
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(reader.readCount, 0, "no reading while a match runs")
        XCTAssertEqual(worker.pending, [matchId])

        // The match is over: the reading runs. A new match starts during it: the reading stops.
        reader.afterEachRead = {
            if reader.readCount == 4 { live.value = LiveState(matchId: "1000", roundMarks: 0, lastPhase: nil) }
        }
        live.value = LiveState()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertNil(try store.screenAnalysis(matchId: matchId), "nothing was written")
        XCTAssertEqual(worker.pending, [matchId], "it starts again later")
        XCTAssertTrue(said.lines.contains { $0.contains("멈췄습니다") })

        // Back to idle: it reads from the first screenshot and writes.
        reader.afterEachRead = nil
        let readsBefore = reader.readCount
        live.value = LiveState()
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(try store.screenAnalysis(matchId: matchId)?.state, "done")
        XCTAssertGreaterThanOrEqual(reader.readCount - readsBefore, 12, "a full run")
        XCTAssertTrue(worker.pending.isEmpty)
        XCTAssertEqual(existingFrames().count, 12, "not cleaned yet")

        // After 60 minutes the sweep cleans up.
        clock.value = endedAt + 61 * 60_000
        Thread.sleep(forTimeInterval: 0.5)
        let keys = Set(try store.keyFrames(matchId: matchId).map { "\($0.at).heic" })
        XCTAssertEqual(existingFrames(), keys)
        XCTAssertTrue(said.lines.contains { $0.hasPrefix("화면 정리:") })
    }

    final class ClockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var v: Int64
        init(_ v: Int64) { self.v = v }
        var value: Int64 { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
    }

    final class Said: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ s: String) { lock.lock(); all.append(s); lock.unlock() }
        var lines: [String] { lock.lock(); defer { lock.unlock() }; return all }
    }

    // MARK: H1

    func testMatchWithoutRoundsIsNotCleanedAndWarns() throws {
        let store = try makeStore()
        try store.beginMatch(id: matchId, at: base)
        try store.endMatch(id: matchId, at: base + 10 * 60_000, reason: "left")
        let reader = FakeReader()
        try plainFrames(reader, count: 6, from: base + 1000)
        let a = analyzer(store, reader)
        a.now = { self.base + 11 * 60_000 }
        guard case .analyzed(let report) = a.analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(try store.screenAnalysis(matchId: matchId)?.namesValid, false)
        XCTAssertTrue(report.notes.contains { $0.contains("정리하지 않습니다") })
        a.now = { self.base + 99 * self.hour }
        XCTAssertEqual(a.cleanup(matchId: matchId), .notDue)
        XCTAssertEqual(existingFrames().count, 6)
        let summary = try XCTUnwrap(try store.match(id: matchId))
        XCTAssertEqual(summary.roundCount, 0)
        XCTAssertTrue(HealthCheck.warning(for: summary, startedMidMatch: false)?.contains("라운드") == true)
        var short = summary
        short.endedAt = (summary.startedAt ?? 0) + 4 * 60_000
        XCTAssertNil(HealthCheck.warning(for: short, startedMidMatch: false))
    }

    // MARK: H3

    func testSweepQueuesStaleMatchesOncePerFrameSet() throws {
        let store = try makeMatch2()
        let clockNow = endedAt + 5000
        let reader = FakeReader()
        // No level on any screenshot: the analysis ends as `no_hud`, which stays "stale" for ever.
        for k in 0..<5 { try addFrame(reader, at: prep(3, Int64(k) * 1000), HUDReading(level: nil)) }
        let live = LiveStateBox()
        let stop = StopFlag()
        let worker = AnalysisWorker(
            dataDir: tmp.appendingPathComponent("data"), live: live, stop: stop, keepFrames: false, reader: reader,
            poll: 0.02, sweepEvery: 0.05, now: { clockNow }, say: { _ in })
        worker.start()
        defer { stop.set(); worker.join(timeout: 5) }
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(try store.screenAnalysis(matchId: matchId)?.state, "no_hud", "queued without any end notice")
        let reads = reader.readCount
        XCTAssertEqual(reads, 5)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(reader.readCount, reads, "the same screenshot set is not tried again")
        // New screenshots make a new set.
        try addFrame(reader, at: prep(3, 20_000), HUDReading(level: 3))
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(reader.readCount, reads + 6)
    }

    func testSweepSkipsMatchesThatAreNotViewableOrCleaned() throws {
        let store = try makeStore()
        let clockNow = endedAt + 5000
        try makeMatch(store, ended: false)  // still open: not viewable
        let reader = FakeReader()
        try plainFrames(reader, count: 4, from: prep(3, 0))
        let stop = StopFlag()
        let worker = AnalysisWorker(
            dataDir: tmp.appendingPathComponent("data"), live: LiveStateBox(), stop: stop, keepFrames: false, reader: reader,
            poll: 0.02, sweepEvery: 0.05, now: { clockNow }, say: { _ in })
        worker.start()
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(reader.readCount, 0)
        // A match with a cut log becomes viewable after 60 minutes.
        try store.endMatch(id: matchId, at: end(22), reason: "log_closed")
        XCTAssertEqual(reader.readCount, 0)
        stop.set(); worker.join(timeout: 5)
        let lateNow = end(22) + 61 * 60_000
        let stop2 = StopFlag()
        let worker2 = AnalysisWorker(
            dataDir: tmp.appendingPathComponent("data"), live: LiveStateBox(), stop: stop2, keepFrames: false, reader: reader,
            poll: 0.02, sweepEvery: 0.05, now: { lateNow }, say: { _ in })
        worker2.start()
        Thread.sleep(forTimeInterval: 0.6)
        stop2.set(); worker2.join(timeout: 5)
        XCTAssertEqual(try store.screenAnalysis(matchId: matchId)?.state, "done")
    }

    // MARK: H7

    func testEveryManualPickWithoutARoundIsListed() throws {
        let store = try makeStore()
        try makeMatch(store, rounds: 10)  // valid names, but round 20 (4-2) does not exist
        try store.setManualPick(matchId: matchId, pickNo: 1, name: "복제")
        try store.setManualPick(matchId: matchId, pickNo: 3, name: "U.R.F")
        let report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        XCTAssertTrue(report.namesValid)
        XCTAssertEqual(report.rounds.first { $0.ordinal == 5 }?.screen?.pick?.name, "복제")
        XCTAssertEqual(report.unplacedPicks.map(\.pickNo), [3])
    }
}

/// H4: the decision of `analyze` is a pure function of three facts.
final class AnalyzeGateTests: XCTestCase {
    func testGate() {
        // A watch holds its lock: only an open row matters.
        XCTAssertEqual(AnalyzeGate.refusal(watchLockHeld: true, tftRunning: false, hasOpenRow: true), .matchRunning)
        XCTAssertNil(AnalyzeGate.refusal(watchLockHeld: true, tftRunning: true, hasOpenRow: false))
        // No watch: TFT decides, whatever the rows say.
        XCTAssertEqual(AnalyzeGate.refusal(watchLockHeld: false, tftRunning: true, hasOpenRow: false), .tftRunning)
        XCTAssertEqual(AnalyzeGate.refusal(watchLockHeld: false, tftRunning: true, hasOpenRow: true), .tftRunning)
        XCTAssertNil(AnalyzeGate.refusal(watchLockHeld: false, tftRunning: false, hasOpenRow: true), "a stale open row")
        XCTAssertNil(AnalyzeGate.refusal(watchLockHeld: false, tftRunning: false, hasOpenRow: false))
        XCTAssertTrue(AnalyzeGate.Refusal.tftRunning.message.contains("TFT가 켜져 있습니다. watch를 켜거나 TFT를 끈 뒤 실행하세요"))
        XCTAssertEqual(AnalyzeGate.tftExecutable, "TFTClient-Mac-Shipping")
    }
}
