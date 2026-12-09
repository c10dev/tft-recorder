import Foundation
import XCTest
@testable import RecorderCore

/// Reader with prepared answers. The files only need to exist; their content is never read.
final class FakeReader: FrameReader, @unchecked Sendable {
    let version = 7
    private let lock = NSLock()
    private var reads: [String: FrameRead] = [:]
    private var fits: [String: WindowFit] = [:]
    private var variants: [String: [[Float]]] = [:]
    private var icons: [String: [Float]] = [:]
    private var hooks: [String: () -> Void] = [:]
    private(set) var readCount = 0
    private var traitRows: [String: [TraitRow]?] = [:]
    private(set) var traitCount = 0
    private var unitBars: [String: [UnitBar]?] = [:]
    private(set) var unitCount = 0
    var defaultFit: WindowFit = .verified
    var afterEachRead: (() -> Void)?

    func set(_ file: String, _ read: FrameRead) { lock.lock(); reads[file] = read; lock.unlock() }
    func setFit(_ file: String, _ fit: WindowFit) { lock.lock(); fits[file] = fit; lock.unlock() }
    func setVariants(_ file: String, slot: Int, _ v: [[Float]]) { lock.lock(); variants["\(file)#\(slot)"] = v; lock.unlock() }
    func setIcon(_ file: String, _ v: [Float]) { lock.lock(); icons[file] = v; lock.unlock() }
    /// The answer of `traits`. A nil answer is a panel that is not visible. A file without answer throws.
    func setTraits(_ file: String, _ rows: [TraitRow]?) { lock.lock(); traitRows[file] = .some(rows); lock.unlock() }
    /// The answer of `units`. A nil answer is a board that is not visible. A file without answer throws.
    func setUnits(_ file: String, _ bars: [UnitBar]?) { lock.lock(); unitBars[file] = .some(bars); lock.unlock() }
    func setHook(_ file: String, _ hook: @escaping () -> Void) { lock.lock(); hooks[file] = hook; lock.unlock() }

    func windowFit(frameAt url: URL) -> WindowFit {
        lock.lock(); defer { lock.unlock() }
        return fits[url.lastPathComponent] ?? defaultFit
    }

    func read(frameAt url: URL) throws -> FrameRead {
        lock.lock()
        readCount += 1
        let r = reads[url.lastPathComponent]
        let hook = hooks[url.lastPathComponent]
        let after = afterEachRead
        lock.unlock()
        hook?()
        after?()
        guard let r else { throw FrameReadError("no answer") }
        return r
    }

    func cardVariants(frameAt url: URL, slot: Int) -> [[Float]]? {
        lock.lock(); defer { lock.unlock() }
        return variants["\(url.lastPathComponent)#\(slot)"]
    }

    func ownedIcon(frameAt url: URL, count: Int) -> [Float]? {
        lock.lock(); defer { lock.unlock() }
        return icons[url.lastPathComponent]
    }

    func units(frameAt url: URL) throws -> [UnitBar]? {
        lock.lock()
        unitCount += 1
        let answer = unitBars[url.lastPathComponent]
        let hook = hooks[url.lastPathComponent]
        lock.unlock()
        hook?()
        guard let answer else { throw FrameReadError("no answer") }
        return answer
    }

    func traits(frameAt url: URL) throws -> [TraitRow]? {
        lock.lock()
        traitCount += 1
        let answer = traitRows[url.lastPathComponent]
        let hook = hooks[url.lastPathComponent]
        lock.unlock()
        hook?()
        guard let answer else { throw FrameReadError("no answer") }
        return answer
    }
}

func unitVector(_ index: Int, size: Int = 8) -> [Float] {
    var v = [Float](repeating: 0, count: size)
    v[index] = 1
    return v
}

final class AnalyzerTests: TempDirTestCase {
    /// Round `n` ends at `base + n * 30 s`. A combat round has its `planning` mark 10 s before its end.
    let base: Int64 = 1_796_700_000_000
    let matchId = "555"

    func end(_ n: Int) -> Int64 { base + Int64(n) * 30_000 }
    func planning(_ n: Int) -> Int64 { end(n) - 10_000 }
    /// A time inside round `n`, `offset` ms after the previous round ended (the mark itself still belongs to round n-1).
    func prep(_ n: Int, _ offset: Int64) -> Int64 { end(n - 1) + 1 + offset }

    func isDraft(_ n: Int) -> Bool { n == 1 || (n >= 5 && Rounds.name(ordinal: n).hasSuffix("-4")) }

    /// A finished match with `rounds` rounds with valid names.
    func makeMatch(_ store: Store, rounds: Int = 22, id: String? = nil, ended: Bool = true) throws {
        let id = id ?? matchId
        try store.beginMatch(id: id, at: base)
        for n in 1...rounds {
            if isDraft(n) {
                try store.addEvent(matchId: id, at: end(n), kind: "phase", subject: "draft")
            } else {
                try store.addEvent(matchId: id, at: planning(n), kind: "phase", subject: "planning")
                try store.addEvent(matchId: id, at: end(n), kind: "phase", subject: "combat")
            }
        }
        if ended { try store.endMatch(id: id, at: end(rounds) + 1000, reason: "left") }
    }

    var framesDir: URL { tmp.appendingPathComponent("data/frames/\(matchId)") }

    /// Creates the (empty) file of a screenshot and sets the answer of the fake reader.
    @discardableResult
    func addFrame(_ reader: FakeReader, at: Int64, _ reading: HUDReading = HUDReading(level: 5), art: [[UInt8]]? = nil,
                  confidence: [Float] = [], fading: Bool = false) throws -> String {
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        let name = "\(at).heic"
        FileManager.default.createFile(atPath: framesDir.appendingPathComponent(name).path, contents: Data("x".utf8))
        reader.set(name, FrameRead(reading: reading, shopArt: art, offerConfidence: confidence, offerFading: fading))
        return name
    }

    func existingFrames() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: framesDir.path)) ?? []).filter(CaptureRules.isFrameFileName))
    }

    func analyzer(_ store: Store, _ reader: FakeReader, keep: Bool = false) -> ScreenAnalyzer {
        ScreenAnalyzer(store: store, reader: reader, options: AnalyzerOptions(keepFrames: keep, concurrency: 2))
    }

    // MARK: Values

    func testOnlyChangesAreStored() throws {
        let store = try makeStore()
        try makeMatch(store)
        let reader = FakeReader()
        let golds = [10, 10, 12, 12, 12, 9]
        for (i, g) in golds.enumerated() {
            try addFrame(reader, at: prep(2, Int64(i) * 2000), HUDReading(level: 3, xp: "2/6", gold: g))
        }
        guard case .analyzed(let report) = analyzer(store, reader, keep: true).analyze(matchId: matchId) else {
            return XCTFail()
        }
        XCTAssertEqual(report.state, "done")
        let rows = try store.readings(matchId: matchId)
        XCTAssertEqual(rows.filter { $0.kind == "gold" }.map(\.value), ["10", "12", "9"])
        XCTAssertEqual(rows.filter { $0.kind == "level" }.map(\.value), ["3"])
        XCTAssertEqual(rows.filter { $0.kind == "xp" }.map(\.value), ["2/6"])
        XCTAssertEqual(rows.filter { $0.kind == "gold" }.map(\.at), [prep(2, 0), prep(2, 4000), prep(2, 10_000)])
    }

    func testLevelAndStageNeverGoDown() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        let readings = [
            HUDReading(stage: "1-2", level: 5, xp: "1/10"), HUDReading(stage: "1-2", level: 5, xp: "1/10"),
            HUDReading(stage: "1-2", level: 6, xp: "0/20"), HUDReading(stage: "1-1", level: 4, xp: "9/9"),
            HUDReading(stage: "1-3", level: 6, xp: "2/20"), HUDReading(stage: "1-3", level: 6, xp: "2/20"),
        ]
        for (i, r) in readings.enumerated() { try addFrame(reader, at: prep(2, 5000 + Int64(i) * 2000), r) }
        guard case .analyzed(let report) = analyzer(store, reader, keep: true).analyze(matchId: matchId) else {
            return XCTFail()
        }
        // The stage that goes back ("1-1") is dropped, so it is not counted as a mismatch.
        XCTAssertEqual(report.stageChecked, 5)
        XCTAssertEqual(report.stageMismatch, 2, "the two 1-3 readings differ from the clock round 1-2")
        let rows = try store.readings(matchId: matchId)
        XCTAssertEqual(rows.filter { $0.kind == "level" }.map(\.value), ["5", "6"])
        XCTAssertEqual(rows.filter { $0.kind == "xp" }.map(\.value), ["1/10", "0/20", "2/20"])
    }

    func makeMatch2() throws -> Store {
        let store = try makeStore()
        try makeMatch(store)
        return store
    }

    func testShopIsStoredAsJSONAndInheritsTheNameOfTheSamePicture() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        let art = (0..<5).map { i in [UInt8](repeating: UInt8(40 + i * 20), count: 1150) }
        try addFrame(reader, at: prep(2, 0), HUDReading(level: 3, shop: [.name("a"), .name("b"), .empty, .name("d"), .unread]), art: art)
        // The second screenshot cannot read b and d: same pictures, so the names carry over. e stays unread.
        try addFrame(reader, at: prep(2, 2000), HUDReading(level: 3, shop: [.name("a"), .unread, .empty, .unread, .unread]), art: art)
        // A new picture in slot 1 is not inherited.
        var changed = art
        changed[1] = [UInt8](repeating: 250, count: 1150)
        try addFrame(reader, at: prep(2, 4000), HUDReading(level: 3, shop: [.name("a"), .unread, .empty, .name("d"), .unread]), art: changed)
        _ = analyzer(store, reader, keep: true).analyze(matchId: matchId)
        let shops = try store.readings(matchId: matchId).filter { $0.kind == "shop" }
        XCTAssertEqual(shops.map(\.value), ["[\"a\",\"b\",\"\",\"d\",null]", "[\"a\",null,\"\",\"d\",null]"])
        XCTAssertEqual(shops.map(\.at), [prep(2, 0), prep(2, 4000)])
    }

    func testStageMismatchIsCountedExceptNearABoundary() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        // Round 2 is "1-2". Frames inside it with a wrong round are mismatches.
        try addFrame(reader, at: prep(2, 5000), HUDReading(stage: "1-2", level: 3))
        try addFrame(reader, at: prep(2, 8000), HUDReading(stage: "1-2", level: 3))
        try addFrame(reader, at: prep(2, 10_000), HUDReading(stage: "1-3", level: 3))
        // Within 3 s of the mark that ends round 2: not compared.
        try addFrame(reader, at: end(2) - 1000, HUDReading(stage: "1-3", level: 3))
        guard case .analyzed(let report) = analyzer(store, reader, keep: true).analyze(matchId: matchId) else {
            return XCTFail()
        }
        XCTAssertEqual(report.stageChecked, 3)
        XCTAssertEqual(report.stageMismatch, 1)
        XCTAssertTrue(report.notes.contains { $0.contains("라운드") }, "more than 5 percent: a note")
        XCTAssertEqual(try store.screenAnalysis(matchId: matchId)?.stageMismatch, 1)
    }

    // MARK: Picks

    /// Offers during the preparation of round 5 (2-1) and an icon afterwards.
    func addAugmentFrames(_ reader: FakeReader, iconIndex: Int?) throws {
        let one = HUDReading(level: 4, augmentOffer: ["A", "B", "C"])
        let two = HUDReading(level: 4, augmentOffer: ["A", "D", "C"])
        let f1 = try addFrame(reader, at: prep(5, 1000), one, confidence: [0.9, 0.9, 0.9])
        let f2 = try addFrame(reader, at: prep(5, 3000), one, confidence: [0.5, 0.5, 0.5])
        _ = try addFrame(reader, at: prep(5, 5000), two, confidence: [0.9, 0.8, 0.9])
        // The picture of each card comes from the screenshot with the clearest name.
        for (slot, name) in [(0, 0), (1, 1), (2, 2)] { reader.setVariants(f1, slot: slot, [unitVector(name)]) }
        reader.setVariants("\(prep(5, 5000)).heic", slot: 1, [unitVector(3)])
        _ = f2
        for k in 0..<5 {
            let f = try addFrame(reader, at: prep(5, 8000 + Int64(k) * 2000), HUDReading(level: 4))
            if let iconIndex { reader.setIcon(f, unitVector(iconIndex)) }
        }
    }

    func testPickIsFoundFromTheIcon() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try addAugmentFrames(reader, iconIndex: 2)  // card C
        guard case .analyzed = analyzer(store, reader, keep: true).analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(try store.picks(matchId: matchId), [PickRow(pickNo: 1, name: "C", source: "auto", score: 1.0)])
        let offers = try store.offers(matchId: matchId)
        // Offers are stored when they change: A B C, then A D C.
        XCTAssertEqual(offers.filter { $0.at == prep(5, 1000) }.map(\.name), ["A", "B", "C"])
        XCTAssertEqual(offers.filter { $0.at == prep(5, 5000) }.map(\.name), ["A", "D", "C"])
        XCTAssertFalse(offers.contains { $0.at == prep(5, 3000) })
        let keys = try store.keyFrames(matchId: matchId)
        XCTAssertEqual(keys.filter { $0.reason == "offer" }.map(\.at), [prep(5, 1000), prep(5, 5000)])
        XCTAssertEqual(keys.filter { $0.reason == "pick" }.count, 1)
    }

    /// Offers in round 5: slot 0 shows `slot0` in turn (name, confidence), the other cards stay B and C.
    /// Pictures: card of slot s is `unitVector(s)`; `art` can give a screenshot of slot 0 another picture
    /// (by the index of the reading). `others` gives the names of the other two cards in a screenshot.
    /// `fading` gives the indexes of the readings whose screenshot shows fading cards.
    /// `nextAfter` is the time from the last offer to the next screenshot. The icon afterwards is card 0.
    func runSlot0(
        _ slot0: [(String, Float)], gap: Int64 = 1000, art: [Int: [[Float]]] = [:], others: [Int: [String?]] = [:],
        nextAfter: Int64? = 500, fading: Set<Int> = []
    ) throws -> (picks: [PickRow], offers: [[String]], keys: [KeyFrameRow]) {
        let store = try makeMatch2()
        let reader = FakeReader()
        for (k, row) in slot0.enumerated() {
            let f = try addFrame(
                reader, at: prep(5, 1000 + Int64(k) * gap),
                HUDReading(level: 4, augmentOffer: [row.0] + (others[k] ?? ["B", "C"])), confidence: [row.1, 0.9, 0.9],
                fading: fading.contains(k))
            for slot in 0..<3 { reader.setVariants(f, slot: slot, slot == 0 ? art[k] ?? [unitVector(0)] : [unitVector(slot)]) }
        }
        if let nextAfter {
            try addFrame(reader, at: prep(5, 1000 + Int64(slot0.count - 1) * gap + nextAfter), HUDReading(level: 4))
        }
        for k in 0..<5 {
            let f = try addFrame(reader, at: prep(5, 8000 + Int64(k) * 1000), HUDReading(level: 4))
            reader.setIcon(f, unitVector(0))
        }
        guard case .analyzed = analyzer(store, reader, keep: true).analyze(matchId: matchId) else {
            XCTFail("not analyzed")
            return ([], [], [])
        }
        let rows = try store.offers(matchId: matchId)
        let sets = Set(rows.map(\.at)).sorted().map { at in rows.filter { $0.at == at }.map(\.name) }
        return (try store.picks(matchId: matchId), sets, try store.keyFrames(matchId: matchId))
    }

    func repeated(_ name: String, _ confidence: Float, _ n: Int) -> [(String, Float)] {
        Array(repeating: (name, confidence), count: n)
    }

    /// The first screenshot is fading in with a wrong text, the last one is fading out with another.
    func testFadingMisreadsGiveOneOfferAndAnAutoPick() throws {
        let r = try runSlot0([("간은 도", 0.3)] + repeated("작은 꾸러미", 0.9, 3) + [("허리띠 제작자 !", 0.3)], fading: [0, 4])
        XCTAssertEqual(r.picks, [PickRow(pickNo: 1, name: "작은 꾸러미", source: "auto", score: 1.0)])
        XCTAssertEqual(r.offers, [["작은 꾸러미", "B", "C"]])
        // The same readings on clear screenshots are two more offers and no pick.
        let clear = try runSlot0([("간은 도", 0.3)] + repeated("작은 꾸러미", 0.9, 3) + [("허리띠 제작자 !", 0.3)])
        XCTAssertEqual(clear.offers.count, 3)
        XCTAssertEqual(clear.picks.map(\.source), ["unknown"])
    }

    func testMisreadNameOfAFadingCardDoesNotChangeOffersOrPick() throws {
        let r = try runSlot0(repeated("작은 꾸러미", 0.9, 3) + [(". 적은 꾸러미", 0.3)], fading: [3])
        XCTAssertEqual(r.picks, [PickRow(pickNo: 1, name: "작은 꾸러미", source: "auto", score: 1.0)])
        XCTAssertEqual(r.offers, [["작은 꾸러미", "B", "C"]])
    }

    func testRomanNumeralNoiseGivesOneOfferAndAnAutoPick() throws {
        let r = try runSlot0(repeated("유리 대포 II", 1.0, 4) + [("유리 대포 |I", 0.3)])
        XCTAssertEqual(r.offers, [["유리 대포 II", "B", "C"]])
        XCTAssertEqual(r.picks.map(\.source), ["auto"])
        XCTAssertEqual(r.picks.first?.name, "유리 대포 II")
    }

    /// Different real augments with the same picture are never joined: two offers and no pick.
    func testRealLookalikesStayApartAndThePickIsUnknown() throws {
        let cases: [[(String, Float)]] = [
            repeated("엄청나게 이로운 효과!", 1, 3) + repeated("엄청나게! 이로운! 효과!", 1, 2),
            repeated("유리 대포", 1, 3) + repeated("유리 대포 ||", 1, 3),
            repeated("전사 수습생", 1, 3) + repeated("탱커 수습생", 0.5, 2),
            repeated("작은 꾸러미", 0.5, 2) + repeated("적은 꾸러미", 0.3, 3),
        ]
        for rows in cases {
            let r = try runSlot0(rows)
            XCTAssertEqual(r.offers.count, 2, "\(rows[0].0)")
            XCTAssertEqual(r.picks.map(\.source), ["unknown"], "\(rows[0].0)")
        }
        let r = try runSlot0(repeated("유리 대포", 1, 3) + repeated("유리 대포II", 0.5, 2) + [("유리 대포 H", 0.5)])
        XCTAssertGreaterThanOrEqual(r.offers.count, 2)
        XCTAssertEqual(r.picks.map(\.source), ["unknown"])
    }

    /// Another picture means another card, even when the fading name looks the same.
    func testPictureDecidesWhetherAFadingNameIsJoined() throws {
        let rows = repeated("작은 꾸러미", 0.9, 3) + [("적은 꾸러미", 0.3)]
        let other = try runSlot0(rows, art: [3: [unitVector(5)]], fading: [3])
        XCTAssertEqual(other.offers.count, 2, "not joined")
        XCTAssertEqual(other.picks.first?.name, "작은 꾸러미")
        XCTAssertEqual(other.picks.first?.source, "auto")
        let same = try runSlot0(rows, fading: [3])
        XCTAssertEqual(same.offers.count, 1)
    }

    func testFadingScreenshotFarFromTheClearOneIsNotJoined() throws {
        let r = try runSlot0(repeated("작은 꾸러미", 0.9, 3) + [("적은 꾸러미", 0.3)], gap: 1500, fading: [3])
        XCTAssertEqual(r.offers.count, 2)
    }

    /// A fading screenshot is no picture candidate when a clear one has the same name.
    func testFadingScreenshotIsNotAPictureCandidateWhenAClearOneExists() throws {
        // The fading reading has the highest confidence but a bad picture. Its picture is too far
        // from the earlier clear one to be joined, so it keeps its name.
        let r = try runSlot0(repeated("작은 꾸러미", 0.5, 2) + [("작은 꾸러미", 0.9)], art: [2: [unitVector(5)]], fading: [2])
        XCTAssertEqual(r.offers, [["작은 꾸러미", "B", "C"]])
        XCTAssertEqual(r.picks, [PickRow(pickNo: 1, name: "작은 꾸러미", source: "auto", score: 1.0)])
        // Without any clear screenshot of that name the fading one is the candidate.
        let only = try runSlot0(repeated("작은 꾸러미", 0.9, 2), fading: [0, 1])
        XCTAssertEqual(only.picks.first?.name, "작은 꾸러미")
    }

    /// Every change of the names as read keeps its screenshot, whatever the other slots show.
    func testKeepsTheScreenshotOfEveryReadChange() throws {
        func kept(_ rows: [(String, Float)], others: [Int: [String?]] = [:], fading: Set<Int> = []) throws -> [Int64] {
            try runSlot0(rows, others: others, fading: fading).keys.filter { $0.reason == "offer" }.map { ($0.at - prep(5, 1000)) / 1000 }
        }
        let first = [("적은 꾸러미", Float(0.3))] + repeated("작은 꾸러미", 0.9, 3)
        XCTAssertEqual(try kept(first, fading: [0]), [0, 1])
        XCTAssertEqual(try kept(repeated("작은 꾸러미", 0.9, 3)), [0])
        // A mark or an unread name in another slot does not lose the first readable screenshot.
        let marked: [String?] = ["B", ". C"], unread: [String?] = ["B", nil]
        XCTAssertEqual(try kept(first, others: [0: marked, 1: marked, 2: marked, 3: marked], fading: [0]), [0, 1])
        XCTAssertEqual(try kept(first, others: [0: unread, 1: unread, 2: unread, 3: unread], fading: [0]), [0, 1])
        XCTAssertEqual(try kept(first, others: [1: marked, 2: [". B", "C"]], fading: [0]), [0, 1, 2, 3])
        // The screenshot of a corrected last reading stays as evidence.
        XCTAssertEqual(try kept(repeated("작은 꾸러미", 0.9, 3) + [("적은 꾸러미", 0.3)], fading: [3]), [0, 3])
    }

    /// A clear last reading is never joined, also when no screenshot follows it.
    func testClearLastReadingBeforeACaptureGapIsNotJoined() throws {
        let rows = repeated("전사 수습생", 1, 2) + [("탱커 수습생", Float(0.5))]
        let r = try runSlot0(rows, nextAfter: nil)
        XCTAssertEqual(r.offers.count, 2)
        XCTAssertEqual(r.picks.map(\.source), ["unknown"])
    }

    /// A fading reading is fixed or dropped whether or not a screenshot follows it.
    func testFadingLastReadingNeedsNoNextScreenshot() throws {
        let rows = repeated("전사 수습생", 1, 2) + [("탱커 수습생", Float(0.5))]
        XCTAssertEqual(try runSlot0(rows, nextAfter: nil, fading: [2]).offers.count, 1)
        XCTAssertEqual(try runSlot0(rows, gap: 1001, nextAfter: nil, fading: [2]).offers.count, 2)
    }

    /// A reroll and a quick pick: only a fading screenshot shows the new card. Its name is not reliable.
    func testNameFromFadingScreenshotsOnlyIsNoAutoPick() throws {
        let rows = repeated("작은 꾸러미", 0.9, 2) + [("허리띠 제작자 !", Float(0.5))]
        let old = [unitVector(5)]
        let r = try runSlot0(rows, gap: 500, art: [0: old, 1: old], fading: [2])
        XCTAssertEqual(r.offers.count, 2)
        XCTAssertEqual(r.picks, [PickRow(pickNo: 1, name: nil, source: "unknown", score: nil)])
        // The clear name was dropped with the appearing card, and only a fading misread is left.
        let lost = try runSlot0(
            [("금빛 운명+", 1), (" ", 0), ("금가 은명+", 0.3)], gap: 500, fading: [0, 2])
        XCTAssertEqual(lost.picks.map(\.source), ["unknown"])
    }

    /// Tiers share the picture. A fading "II" after a clear name without it can be a reroll.
    func testFadingHigherTierIsNotJoined() throws {
        for (a, b) in [("유리 대포", "유리 대포 II"), ("영웅 꾸러미+", "영웅 꾸러미++")] {
            let r = try runSlot0(repeated(a, 1, 2) + [(b, 1)], gap: 500, fading: [2])
            XCTAssertEqual(r.offers.map { $0[0] }, [a, b])
            XCTAssertEqual(r.picks.map(\.source), ["unknown"])
        }
        // A lost stroke is a misread of the same card.
        let r = try runSlot0(repeated("유리 대포 II", 1, 2) + [("유리 대포 I", 0.3)], gap: 500, fading: [2])
        XCTAssertEqual(r.picks.first?.name, "유리 대포 II")
    }

    /// If every screenshot counts as fading (an unmeasured window size), no offer and no pick is lost.
    func testAllFadingScreenshotsKeepTheirNames() throws {
        let old = [unitVector(5)]
        let r = try runSlot0(
            repeated("작은 꾸러미", 0.9, 2) + repeated("절정", 0.9, 2), gap: 500, art: [0: old, 1: old], fading: [0, 1, 2, 3])
        XCTAssertEqual(r.offers.map { $0[0] }, ["작은 꾸러미", "절정"])
        XCTAssertEqual(r.picks.first?.name, "절정")
        XCTAssertEqual(r.picks.first?.source, "auto")
    }

    func testTwoFadingScreenshotsAtTheStartAreDropped() throws {
        let r = try runSlot0(repeated("적은 꾸러미", 0.3, 2) + repeated("작은 꾸러미", 0.9, 3), gap: 500, fading: [0, 1])
        XCTAssertEqual(r.offers, [["작은 꾸러미", "B", "C"]])
        XCTAssertEqual(r.picks.map(\.source), ["auto"])
    }

    func testUnclearIconGivesAnUnknownPick() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try addAugmentFrames(reader, iconIndex: 6)  // matches no card
        _ = analyzer(store, reader, keep: true).analyze(matchId: matchId)
        XCTAssertEqual(try store.picks(matchId: matchId), [PickRow(pickNo: 1, name: nil, source: "unknown", score: nil)])
    }

    func testNoIconsMeansUnknownAndNoOffersMeansNoPick() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try addAugmentFrames(reader, iconIndex: nil)
        _ = analyzer(store, reader, keep: true).analyze(matchId: matchId)
        XCTAssertEqual(try store.picks(matchId: matchId).map(\.source), ["unknown"])

        let other = FakeReader()
        let second = try makeStore2(id: "556")
        for k in 0..<3 {
            let name = "\(prep(5, Int64(k) * 2000)).heic"
            let dir = tmp.appendingPathComponent("data/frames/556")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data("x".utf8))
            other.set(name, FrameRead(reading: HUDReading(level: 4)))
        }
        _ = analyzer(second, other, keep: true).analyze(matchId: "556")
        XCTAssertEqual(try second.picks(matchId: "556"), [])
    }

    func makeStore2(id: String) throws -> Store {
        let store = try makeStore()
        try makeMatch(store, id: id)
        return store
    }

    func testManualPickIsKeptAndRerunIsIdempotent() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try addAugmentFrames(reader, iconIndex: 2)
        try store.setManualPick(matchId: matchId, pickNo: 1, name: "내 선택")
        try store.setManualPick(matchId: matchId, pickNo: 2, name: "다른 선택")
        let a = analyzer(store, reader, keep: true)
        _ = a.analyze(matchId: matchId)
        let first = try dump(store)
        XCTAssertEqual(try store.picks(matchId: matchId).map(\.source), ["manual", "manual"])
        XCTAssertEqual(try store.picks(matchId: matchId).first?.name, "내 선택")
        _ = a.analyze(matchId: matchId)
        XCTAssertEqual(try dump(store), first, "same result")
        XCTAssertEqual(try store.rows("SELECT COUNT(*) FROM screen_analysis") { $0.int(0) }, [1])
    }

    func testAutoPickIsReplacedByAnAnalysisButNotByManualOnes() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try addAugmentFrames(reader, iconIndex: 2)
        let a = analyzer(store, reader, keep: true)
        _ = a.analyze(matchId: matchId)
        XCTAssertEqual(try store.picks(matchId: matchId).first?.source, "auto")
        try store.setManualPick(matchId: matchId, pickNo: 1, name: "손으로")
        _ = a.analyze(matchId: matchId)
        XCTAssertEqual(try store.picks(matchId: matchId), [PickRow(pickNo: 1, name: "손으로", source: "manual", score: nil)])
    }

    func dump(_ store: Store) throws -> [String] {
        var lines: [String] = []
        lines += try store.readings(matchId: matchId).map { "r \($0)" }
        lines += try store.offers(matchId: matchId).map { "o \($0)" }
        lines += try store.picks(matchId: matchId).map { "p \($0)" }
        lines += try store.keyFrames(matchId: matchId).map { "k \($0)" }
        if var a = try store.screenAnalysis(matchId: matchId) {
            a.analyzedAt = 0
            lines.append("a \(a)")
        }
        return lines
    }

    // MARK: Cleanup

    func testKeyFramesBeforeEachPlanningMark() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try addFrame(reader, at: planning(3) - 5000)
        try addFrame(reader, at: planning(3) - 1500)
        try addFrame(reader, at: planning(3) - 100)
        try addFrame(reader, at: planning(3) + 500)
        let before = existingFrames()
        _ = analyzer(store, reader).analyze(matchId: matchId)
        XCTAssertEqual(try store.keyFrames(matchId: matchId), [KeyFrameRow(at: planning(3) - 100, reason: "planning")])
        XCTAssertEqual(existingFrames(), before, "analysis deletes nothing")
    }

    func testNothingIsDeletedWhenTheCommitFails() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        for k in 0..<5 { try addFrame(reader, at: prep(3, Int64(k) * 2000), HUDReading(level: 3, gold: k + 10)) }
        let before = existingFrames()
        let a = analyzer(store, reader)
        struct Boom: Error {}
        a.persist = { _, _ in throw Boom() }
        guard case .failed = a.analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(existingFrames(), before)
        XCTAssertNil(try store.screenAnalysis(matchId: matchId))
    }

    func testNothingIsDeletedWhenStopped() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        for k in 0..<12 { try addFrame(reader, at: prep(3, Int64(k) * 2000), HUDReading(level: 3, gold: k + 10)) }
        let before = existingFrames()
        let stopAfter = StopAfter(3)
        reader.afterEachRead = { stopAfter.tick() }
        let outcome = analyzer(store, reader).analyze(matchId: matchId) { stopAfter.stopped }
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(existingFrames(), before)
        XCTAssertNil(try store.screenAnalysis(matchId: matchId))
        XCTAssertLessThan(reader.readCount, 12, "stops before the end")
        XCTAssertEqual(try store.readings(matchId: matchId), [])
    }

    final class StopAfter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private let limit: Int
        init(_ limit: Int) { self.limit = limit }
        func tick() { lock.lock(); n += 1; lock.unlock() }
        var stopped: Bool { lock.lock(); defer { lock.unlock() }; return n >= limit }
    }

    func testNoHudDeletesNothing() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        // 1 of 6 frames shows a level: 16 percent, below 20.
        for k in 0..<6 { try addFrame(reader, at: prep(3, Int64(k) * 2000), HUDReading(level: k == 0 ? 3 : nil)) }
        let before = existingFrames()
        guard case .analyzed(let report) = analyzer(store, reader).analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(report.state, "no_hud")
        XCTAssertEqual(existingFrames(), before)
        XCTAssertEqual(try store.screenAnalysis(matchId: matchId)?.state, "no_hud")
        XCTAssertEqual(try store.readings(matchId: matchId), [])
    }

    func testTwentyPercentOfHudFramesIsEnough() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        for k in 0..<5 { try addFrame(reader, at: prep(3, Int64(k) * 2000), HUDReading(level: k == 0 ? 3 : nil)) }
        guard case .analyzed(let report) = analyzer(store, reader, keep: true).analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(report.state, "done")
    }

    func testUnsupportedSizeReadsNothingAndDeletesNothing() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        reader.defaultFit = .unsupported
        for k in 0..<4 { try addFrame(reader, at: prep(3, Int64(k) * 2000)) }
        let before = existingFrames()
        guard case .analyzed(let report) = analyzer(store, reader).analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(report.state, "unsupported")
        XCTAssertEqual(reader.readCount, 0)
        XCTAssertEqual(existingFrames(), before)
        let row = try XCTUnwrap(try store.screenAnalysis(matchId: matchId))
        XCTAssertEqual(row.state, "unsupported")
        XCTAssertFalse(row.verified)
    }

    func testOtherSupportedSizeIsReadButNotVerified() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        reader.defaultFit = .supported
        for k in 0..<3 { try addFrame(reader, at: prep(3, Int64(k) * 2000), HUDReading(level: 3)) }
        guard case .analyzed(let report) = analyzer(store, reader, keep: true).analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertFalse(report.verified)
        XCTAssertTrue(report.notes.contains("이 창 크기는 정확도를 재지 않았습니다"))
        XCTAssertEqual(try store.screenAnalysis(matchId: matchId)?.verified, false)

        let exact = FakeReader()
        try? FileManager.default.removeItem(at: framesDir)
        for k in 0..<3 { try addFrame(exact, at: prep(3, Int64(k) * 2000), HUDReading(level: 3)) }
        _ = analyzer(store, exact, keep: true).analyze(matchId: matchId)
        XCTAssertEqual(try store.screenAnalysis(matchId: matchId)?.verified, true)
    }

    func testKeepFramesDeletesNothing() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        for k in 0..<6 { try addFrame(reader, at: prep(3, Int64(k) * 2000), HUDReading(level: 3, gold: 10 + k)) }
        let before = existingFrames()
        _ = analyzer(store, reader, keep: true).analyze(matchId: matchId)
        XCTAssertEqual(existingFrames(), before)
    }

    // MARK: Preconditions

    func testAMatchInProgressIsRefused() throws {
        let store = try makeStore()
        try makeMatch(store, ended: false)
        let reader = FakeReader()
        try addFrame(reader, at: prep(2, 0))
        guard case .refused = analyzer(store, reader).analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(reader.readCount, 0)
        XCTAssertEqual(existingFrames().count, 1)
    }

    func testUnknownMatchAndUnsafeIdAreRefused() throws {
        let store = try makeStore()
        let reader = FakeReader()
        guard case .refused = analyzer(store, reader).analyze(matchId: "nope") else { return XCTFail() }
        guard case .refused = analyzer(store, reader).analyze(matchId: "../x") else { return XCTFail() }
    }

    func testNoFramesFolder() throws {
        let store = try makeMatch2()
        XCTAssertEqual(analyzer(store, FakeReader()).analyze(matchId: matchId), .noFrames)
    }

    func testAnotherProcessHoldingTheLock() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        try addFrame(reader, at: prep(2, 0))
        let fd = open(framesDir.appendingPathComponent(".lock").path, O_RDWR | O_CREAT, 0o600)
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertEqual(analyzer(store, reader).analyze(matchId: matchId), .locked)
        close(fd)
        guard case .analyzed = analyzer(store, reader, keep: true).analyze(matchId: matchId) else { return XCTFail() }
    }

    func testNamesOfInvalidRoundsGiveNoAugments() throws {
        let store = try makeStore()
        // A match whose marks break the naming rule: a draft in round 2.
        try store.beginMatch(id: matchId, at: base)
        try store.addEvent(matchId: matchId, at: end(1), kind: "phase", subject: "draft")
        try store.addEvent(matchId: matchId, at: end(2), kind: "phase", subject: "draft")
        try store.endMatch(id: matchId, at: end(3), reason: "left")
        let reader = FakeReader()
        try addAugmentFrames(reader, iconIndex: 2)
        _ = analyzer(store, reader, keep: true).analyze(matchId: matchId)
        XCTAssertEqual(try store.offers(matchId: matchId), [])
        XCTAssertEqual(try store.picks(matchId: matchId), [])
    }

    // MARK: Report

    func testReportShowsGoldLevelShopAndAugmentPerRound() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        let art = (0..<5).map { i in [UInt8](repeating: UInt8(40 + i * 20), count: 1150) }
        try addFrame(reader, at: prep(2, 1000), HUDReading(level: 3, gold: 10, shop: [.name("a"), .name("b"), .name("c"), .name("d"), .name("e")]), art: art)
        try addFrame(reader, at: prep(2, 5000), HUDReading(level: 3, gold: 4, shop: [.name("a"), .empty, .name("c"), .name("d"), .name("e")]), art: art)
        try addFrame(reader, at: prep(3, 1000), HUDReading(level: 4, gold: 16, shop: [.name("x"), .name("y"), .name("c"), .name("d"), .name("e")]), art: art)
        try addFrame(reader, at: prep(3, 6000), HUDReading(level: 4, gold: 12))
        try addAugmentFrames(reader, iconIndex: 2)
        _ = analyzer(store, reader, keep: true).analyze(matchId: matchId)
        let report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        let r2 = try XCTUnwrap(report.rounds.first { $0.ordinal == 2 }?.screen)
        XCTAssertEqual(r2.goldStart, 10)
        XCTAssertEqual(r2.goldEnd, 4)
        XCTAssertEqual(r2.levelStart, 3)
        XCTAssertEqual(r2.newShops, 1, "the purchase that empties slot 2 is not a new shop")
        let r3 = try XCTUnwrap(report.rounds.first { $0.ordinal == 3 }?.screen)
        XCTAssertEqual(r3.goldStart, 16, "nothing is carried over from round 2")
        XCTAssertEqual(r3.goldEnd, 12)
        XCTAssertEqual(r3.levelStart, 4)
        XCTAssertEqual(r3.levelEnd, 4)
        XCTAssertEqual(r3.newShops, 1)
        let r5 = try XCTUnwrap(report.rounds.first { $0.ordinal == 5 }?.screen)
        XCTAssertEqual(r5.pickNo, 1)
        XCTAssertEqual(r5.offers, [["A", "B", "C"], ["A", "D", "C"]])
        XCTAssertEqual(r5.pick?.name, "C")
        XCTAssertEqual(r5.pick?.source, "auto")
        XCTAssertEqual(report.screenAnalysis?.state, "done")
    }

    func testReportShowsAManualPickWithoutAnyScreenAnalysis() throws {
        let store = try makeMatch2()
        try store.setManualPick(matchId: matchId, pickNo: 2, name: "작은 꾸러미")
        let report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        XCTAssertNil(report.screenAnalysis)
        XCTAssertEqual(report.rounds.first { $0.ordinal == 13 }?.screen?.pick?.name, "작은 꾸러미")
        XCTAssertNil(report.rounds.first { $0.ordinal == 2 }?.screen)
    }

    func testRoundsWithoutScreenDataHaveNoScreenPart() throws {
        let store = try makeMatch2()
        let report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        XCTAssertTrue(report.rounds.allSatisfy { $0.screen == nil })
    }

    func testWriteReplacesTheAutomaticResultInOneTransaction() throws {
        let store = try makeMatch2()
        let row = ScreenAnalysisRow(matchId: matchId, analyzedAt: 1, readerVersion: 1, state: "done", frames: 1, hudFrames: 1, stageMismatch: 0, verified: true)
        var first = ScreenResult(analysis: row)
        first.readings = [ReadingRow(at: 5, kind: "gold", value: "1")]
        first.picks = [PickRow(pickNo: 1, name: "x", source: "auto", score: 0.9)]
        try store.writeScreenResult(first)
        var second = ScreenResult(analysis: row)
        second.readings = [ReadingRow(at: 6, kind: "gold", value: "2")]
        try store.writeScreenResult(second)
        XCTAssertEqual(try store.readings(matchId: matchId), [ReadingRow(at: 6, kind: "gold", value: "2")])
        XCTAssertEqual(try store.picks(matchId: matchId), [])
        // An invalid row rolls back everything, including the delete.
        var bad = ScreenResult(analysis: row)
        bad.picks = [PickRow(pickNo: 9, name: "x", source: "auto", score: nil)]
        XCTAssertThrowsError(try store.writeScreenResult(bad))
        XCTAssertEqual(try store.readings(matchId: matchId), [ReadingRow(at: 6, kind: "gold", value: "2")])
    }

    func testHealthWarning() {
        func summary(rounds: Int, purchases: Int, snapshots: Int) -> MatchSummary {
            MatchSummary(
                id: "9", startedAt: 1, endedAt: 2, endReason: "left", queueType: nil, roundCount: rounds,
                purchaseCount: purchases, planningCount: rounds, coveredPlanningCount: 0, snapshotCount: snapshots)
        }
        XCTAssertNil(HealthCheck.warning(for: summary(rounds: 30, purchases: 5, snapshots: 3), startedMidMatch: false))
        XCTAssertNil(HealthCheck.warning(for: summary(rounds: 4, purchases: 0, snapshots: 0), startedMidMatch: false))
        let both = HealthCheck.warning(for: summary(rounds: 5, purchases: 0, snapshots: 0), startedMidMatch: false)
        XCTAssertTrue(both?.contains("패치로 기록 형식이 바뀌었을 수 있습니다") == true)
        XCTAssertTrue(both?.contains("구매") == true && both?.contains("보드 사본") == true)
        let mid = HealthCheck.warning(for: summary(rounds: 9, purchases: 3, snapshots: 0), startedMidMatch: true)
        XCTAssertNil(mid, "no board warning when watch started in the match")
        let midNoBuy = HealthCheck.warning(for: summary(rounds: 9, purchases: 0, snapshots: 0), startedMidMatch: true)
        XCTAssertTrue(midNoBuy?.contains("구매") == true && midNoBuy?.contains("보드 사본") == false)
    }
}

final class AugmentMatcherTests: XCTestCase {
    func testThresholds() {
        XCTAssertEqual(AugmentMatcher.decide(scores: ["a": 0.70, "b": 0.50]).name, "a")
        XCTAssertNil(AugmentMatcher.decide(scores: ["a": 0.69, "b": 0.10]).name, "below the minimum")
        XCTAssertEqual(AugmentMatcher.decide(scores: ["a": 0.85, "b": 0.70]).name, "a")
        XCTAssertNil(AugmentMatcher.decide(scores: ["a": 0.85, "b": 0.71]).name, "second place too close")
        XCTAssertEqual(AugmentMatcher.decide(scores: ["a": 0.80]).name, "a", "one name has no second place")
        XCTAssertNil(AugmentMatcher.decide(scores: [:]).name)
    }

    func testAmbiguousAndWeak() {
        XCTAssertTrue(AugmentMatcher.decide(scores: ["a": 0.9, "b": 0.85]).isAmbiguous)
        XCTAssertFalse(AugmentMatcher.decide(scores: ["a": 0.5, "b": 0.45]).isAmbiguous)
        XCTAssertFalse(AugmentMatcher.decide(scores: ["a": 0.9, "b": 0.2]).isAmbiguous)
    }

    private func clear(_ n: String, _ s: Double = 0.8) -> AugmentMatcher.FrameDecision {
        AugmentMatcher.FrameDecision(name: n, score: s, runnerUp: 0.2)
    }
    private let weak = AugmentMatcher.FrameDecision(name: nil, score: 0.2, runnerUp: 0.1)
    private let ambiguous = AugmentMatcher.FrameDecision(name: nil, score: 0.8, runnerUp: 0.75)

    func testCombine() {
        XCTAssertEqual(AugmentMatcher.combine([clear("a", 0.8), clear("a", 0.9)]), .auto(name: "a", score: 0.85000000000000009))
        XCTAssertEqual(AugmentMatcher.combine([weak, clear("a"), clear("a"), clear("a"), clear("a")]), .auto(name: "a", score: 0.8))
        XCTAssertEqual(AugmentMatcher.combine([clear("a"), clear("b")]), .unknown, "split result")
        XCTAssertEqual(AugmentMatcher.combine([clear("a"), clear("a"), ambiguous]), .unknown)
        XCTAssertEqual(AugmentMatcher.combine([weak, weak, weak]), .unknown)
        XCTAssertEqual(AugmentMatcher.combine([weak, clear("a")]), .unknown, "half or less is no majority")
        XCTAssertEqual(AugmentMatcher.combine([]), .unknown)
    }

    func testSpread() {
        XCTAssertEqual(AugmentMatcher.spread(count: 0), [])
        XCTAssertEqual(AugmentMatcher.spread(count: 3), [0, 1, 2])
        XCTAssertEqual(AugmentMatcher.spread(count: 5), [0, 1, 2, 3, 4])
        XCTAssertEqual(AugmentMatcher.spread(count: 9), [0, 2, 4, 6, 8])
        XCTAssertEqual(AugmentMatcher.spread(count: 25), [0, 6, 12, 18, 24])
        XCTAssertEqual(AugmentMatcher.spread(count: 6).count, 5)
    }

    func testDotProduct() {
        XCTAssertEqual(AugmentMatcher.dot([1, 0], [1, 0]), 1)
        XCTAssertEqual(AugmentMatcher.dot([1, 0], [0, 1]), 0)
        XCTAssertEqual(AugmentMatcher.dot([1], [1, 0]), -1)
        XCTAssertEqual(AugmentMatcher.bestScore(icon: [1, 0], variants: [[0, 1], [1, 0]]), 1)
    }
}
