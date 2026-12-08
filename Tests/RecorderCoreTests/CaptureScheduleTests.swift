import Foundation
import XCTest
@testable import RecorderCore

final class CaptureScheduleTests: TempDirTestCase {
    func testNoCaptureOutsideAMatch() {
        XCTAssertNil(CaptureSchedule.interval(for: LiveState()))
        XCTAssertNil(CaptureSchedule.interval(for: LiveState(matchId: nil, roundMarks: 4, lastPhase: .combat)))
    }

    func testNormalInterval() {
        XCTAssertEqual(CaptureSchedule.interval(for: LiveState(matchId: "1", roundMarks: 0, lastPhase: nil)), 2.0)
        XCTAssertEqual(CaptureSchedule.interval(for: LiveState(matchId: "1", roundMarks: 7, lastPhase: .planning)), 2.0)
        XCTAssertEqual(CaptureSchedule.interval(for: LiveState(matchId: "1", roundMarks: 5, lastPhase: .combat)), 2.0)
    }

    func testAugmentWindowRunsFromTheMarkUntilThePlanningMark() {
        for marks in [4, 12, 19] {
            XCTAssertEqual(CaptureSchedule.interval(for: LiveState(matchId: "1", roundMarks: marks, lastPhase: .combat)), 0.5)
            XCTAssertEqual(CaptureSchedule.interval(for: LiveState(matchId: "1", roundMarks: marks, lastPhase: .draft)), 0.5)
            XCTAssertEqual(CaptureSchedule.interval(for: LiveState(matchId: "1", roundMarks: marks, lastPhase: .planning)), 2.0)
        }
        XCTAssertEqual(CaptureSchedule.interval(for: LiveState(matchId: "1", roundMarks: 3, lastPhase: .combat)), 2.0)
        XCTAssertEqual(CaptureSchedule.interval(for: LiveState(matchId: "1", roundMarks: 13, lastPhase: .combat)), 2.0)
    }

    func testLateCaptureSkipsMissedTurns() {
        XCTAssertEqual(CaptureSchedule.nextDue(previousDue: 10, now: 10.1, interval: 2), 12, accuracy: 1e-9)
        XCTAssertEqual(CaptureSchedule.nextDue(previousDue: 10, now: 13.5, interval: 2), 14, accuracy: 1e-9)
        XCTAssertEqual(CaptureSchedule.nextDue(previousDue: 10, now: 14, interval: 2), 16, accuracy: 1e-9)
        XCTAssertEqual(CaptureSchedule.nextDue(previousDue: 10, now: 9, interval: 0.5), 10.5, accuracy: 1e-9)
    }

    func testNamesAndFolders() {
        XCTAssertTrue(CaptureRules.isSafeMatchId("1234567890"))
        XCTAssertTrue(CaptureRules.isSafeMatchId("log-1796"))
        XCTAssertFalse(CaptureRules.isSafeMatchId("../x"))
        XCTAssertFalse(CaptureRules.isSafeMatchId("a/b"))
        XCTAssertFalse(CaptureRules.isSafeMatchId(""))
        XCTAssertTrue(CaptureRules.isFrameFileName("1796702377790.heic"))
        XCTAssertFalse(CaptureRules.isFrameFileName("1796702377790.heic.part"))
        XCTAssertFalse(CaptureRules.isFrameFileName("179670237779.heic"))
        XCTAssertFalse(CaptureRules.isFrameFileName("x796702377790.heic"))
        XCTAssertEqual(CaptureRules.epochMs(ofFrameFileName: "1796702377790.heic"), 1_796_702_377_790)
        XCTAssertEqual(CaptureRules.fileName(epochMs: 1_796_702_377_790), "1796702377790.heic")
    }

    // MARK: Live state of the tracker

    private var oneMatch: [String] {
        [
            L.gameId(sec(0), 111), L.gameplayStart(sec(1)), L.draft(sec(10)), L.planning(sec(20)), L.combat(sec(30)),
            L.planning(sec(40)), L.combat(sec(50)),
        ]
    }

    func testLiveStateFollowsTheMatch() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        XCTAssertEqual(tracker.live.value, LiveState())
        feed(Array(oneMatch.prefix(3)), to: tracker)
        XCTAssertEqual(tracker.live.value, LiveState(matchId: "111", roundMarks: 1, lastPhase: .draft))
        feed(Array(oneMatch.dropFirst(3)), to: tracker)
        XCTAssertEqual(tracker.live.value, LiveState(matchId: "111", roundMarks: 3, lastPhase: .combat))
        feed([L.gameplayEnd(sec(60))], to: tracker)
        XCTAssertEqual(tracker.live.value, LiveState())
    }

    func testRereadingTheLogDoesNotCountMarksTwice() throws {
        let store = try makeStore()
        for _ in 0..<2 {
            let tracker = MatchTracker(store: store)
            feed(oneMatch, to: tracker)
            // The match is still open after the reread: the state shows it once.
            XCTAssertEqual(tracker.live.value, LiveState(matchId: "111", roundMarks: 3, lastPhase: .combat))
        }
    }

    func testPastMatchesOfAnOldLogLeaveNoLiveMatch() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        feed(oneMatch + [L.gameplayEnd(sec(60)), L.gameId(sec(100), 222), L.gameplayStart(sec(101)), L.gameplayEnd(sec(150))], to: tracker)
        XCTAssertNil(tracker.live.value.matchId)
        tracker.logClosed()
        XCTAssertNil(tracker.live.value.matchId)
    }

    func testRunningMatchAfterTheRereadIsLive() throws {
        let store = try makeStore()
        let tracker = MatchTracker(store: store)
        feed([L.gameId(sec(0), 1), L.gameplayStart(sec(1)), L.gameplayEnd(sec(20))] + oneMatch.map { $0 }, to: tracker)
        XCTAssertEqual(tracker.live.value.matchId, "111")
        tracker.logClosed()
        XCTAssertNil(tracker.live.value.matchId)
    }

    // MARK: Saving

    func testSavedFrameHasTheRightNamePlaceAndPermissions() throws {
        let c = ImageTools.canvas(64, 48)
        c.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let image = try XCTUnwrap(c.makeImage())
        let data = tmp.appendingPathComponent("data")
        let capture = WindowCapture(dataDir: data)
        let at = Date(timeIntervalSince1970: 1_796_702_377.790)
        guard case .saved(let url) = capture.save(image, matchId: "1234567890", requestedAt: at) else { return XCTFail() }
        XCTAssertEqual(url.lastPathComponent, "1796702377790.heic")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "1234567890")
        var st = stat()
        XCTAssertEqual(stat(url.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        XCTAssertEqual(stat(url.deletingLastPathComponent().path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o700)
        XCTAssertEqual(stat(data.appendingPathComponent("frames").path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o700)
        let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertEqual(names, ["1796702377790.heic"], "no temporary file is left")
        XCTAssertEqual(ImageTools.size(of: url)?.width, 64)
        XCTAssertEqual(capture.capture(matchId: "../x", requestedAt: at), .failed("판 id가 폴더 이름으로 쓸 수 없는 형식입니다"))
    }

    // MARK: Runner

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [String] = []
        private(set) var notices: [String] = []
        func call(_ id: String) { lock.lock(); calls.append(id); lock.unlock() }
        func notice(_ text: String) { lock.lock(); notices.append(text); lock.unlock() }
        var callCount: Int { lock.lock(); defer { lock.unlock() }; return calls.count }
        var noticeCount: Int { lock.lock(); defer { lock.unlock() }; return notices.count }
    }

    func testRunnerCapturesOnlyInAMatchAndReportsAnErrorOnce() throws {
        let box = LiveStateBox()
        let counter = Counter()
        let runner = CaptureRunner(
            dataDir: tmp, live: box,
            capture: { id, _ in counter.call(id); return .failed("boom") },
            freeBytes: { _ in 100_000_000_000 },
            notify: { counter.notice($0) })
        runner.start()
        defer { runner.stop() }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(counter.callCount, 0, "no capture outside a match")
        box.value = LiveState(matchId: "5", roundMarks: 4, lastPhase: .combat)  // augment window: 0.5 s
        Thread.sleep(forTimeInterval: 1.4)
        XCTAssertGreaterThanOrEqual(counter.callCount, 3)
        XCTAssertEqual(counter.noticeCount, 1, "one report per error and match")
        box.value = LiveState()
        Thread.sleep(forTimeInterval: 0.3)
        let after = counter.callCount
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(counter.callCount, after, "no capture after the match")
    }

    func testRunnerStopsWhenTheDiskIsAlmostFull() throws {
        let box = LiveStateBox()
        let counter = Counter()
        let runner = CaptureRunner(
            dataDir: tmp, live: box,
            capture: { id, _ in counter.call(id); return .noWindow },
            freeBytes: { _ in 1_000_000_000 },
            notify: { counter.notice($0) })
        runner.start()
        defer { runner.stop() }
        box.value = LiveState(matchId: "5", roundMarks: 12, lastPhase: .combat)
        Thread.sleep(forTimeInterval: 1.3)
        XCTAssertEqual(counter.callCount, 0)
        XCTAssertEqual(counter.noticeCount, 1)
    }
}
