import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import RecorderCore

private func row(_ slot: Int, _ tier: TraitTier, _ name: String? = nil, _ count: Int? = nil) -> TraitRow {
    TraitRow(slot: slot, tier: tier, name: name, count: count)
}

/// Nine lines for `panel`: the given lines on top, nil below.
private func nine(_ top: [TraitRow?], rest: TraitRow? = nil) -> [TraitRow?] {
    top + Array(repeating: rest, count: 9 - top.count)
}

final class TraitRuleTests: XCTestCase {
    func testTierOfEveryColour() {
        let empty = (27, 37, 38)
        XCTAssertNil(TraitRules.tier(fill: empty, out: empty, line: (48, 58, 46)))
        XCTAssertEqual(TraitRules.tier(fill: (22, 23, 23), out: (37, 39, 40), line: (0, 0, 0)), .off)
        XCTAssertEqual(TraitRules.tier(fill: (109, 78, 53), out: (46, 29, 20), line: (0, 0, 0)), .bronze)
        XCTAssertEqual(TraitRules.tier(fill: (127, 153, 155), out: (44, 54, 54), line: (0, 0, 0)), .silver)
        XCTAssertEqual(TraitRules.tier(fill: (146, 121, 62), out: (54, 44, 20), line: (0, 0, 0)), .gold)
        XCTAssertEqual(TraitRules.tier(fill: (222, 138, 70), out: (51, 27, 6), line: (0, 0, 0)), .unique)
        // Another bright icon with a dark outline.
        XCTAssertEqual(TraitRules.tier(fill: (100, 60, 200), out: (30, 30, 30), line: (0, 0, 0)), .other)
        // Bright outline, or a dim icon: covered.
        XCTAssertEqual(TraitRules.tier(fill: (100, 60, 200), out: (90, 90, 90), line: (0, 0, 0)), .covered)
        XCTAssertEqual(TraitRules.tier(fill: (60, 60, 60), out: (30, 30, 30), line: (0, 0, 0)), .covered)
    }

    func testTierTolerances() {
        let line = (0, 0, 0)
        XCTAssertEqual(TraitRules.tier(fill: (109 + 14, 78, 53 - 14), out: (46, 29 + 8, 20), line: line), .bronze)
        XCTAssertNotEqual(TraitRules.tier(fill: (109 + 15, 78, 53), out: (46, 29, 20), line: line), .bronze)
        // An empty line needs the line colour too.
        XCTAssertNotNil(TraitRules.tier(fill: (27, 37, 38), out: (27, 37, 38), line: (80, 58, 46)))
        // Unique needs a red of 195 or more.
        XCTAssertNotEqual(TraitRules.tier(fill: (194, 138, 70), out: (51, 27, 6), line: line), .unique)
    }

    func testNameCleanup() {
        XCTAssertEqual(TraitRules.name("•매니저"), "매니저")
        XCTAssertEqual(TraitRules.name("R&B."), "R&B")
        XCTAssertEqual(TraitRules.name("K/DA"), "K/DA")
        XCTAssertEqual(TraitRules.name("  Ionic   Spark \n"), "Ionic Spark")
        XCTAssertEqual(TraitRules.name("lonic Spark"), "Ionic Spark")
        XCTAssertEqual(TraitRules.name("Blue"), "Blue")
        XCTAssertEqual(TraitRules.name("lUX"), "lUX")
        XCTAssertEqual(TraitRules.name("l"), "l")
        XCTAssertEqual(TraitRules.name("l 매니저"), "l 매니저")
        XCTAssertNil(TraitRules.name(""))
        XCTAssertNil(TraitRules.name(" • . "))
    }

    func testPanelAllCoveredIsNotThePanel() {
        XCTAssertNil(TraitRules.panel(nine([], rest: row(1, .covered))))
        // Rule 2 comes first: a nameless `other` line is covered.
        XCTAssertNil(TraitRules.panel(nine([], rest: row(1, .other, "x", nil))))
        XCTAssertNil(TraitRules.panel([TraitRow?](repeating: nil, count: 8)), "needs nine lines")
    }

    func testPanelOtherWithoutNameOrCountIsCovered() {
        let r = TraitRules.panel(nine([row(1, .other, nil, 2), row(2, .other, "A", nil), row(3, .other, "B", 3)]))
        XCTAssertEqual(r, [row(1, .covered), row(2, .covered), row(3, .other, "B", 3)])
    }

    func testPanelDropsCoveredLinesBelowTheFirstEmptyLine() {
        var lines = nine([row(1, .gold, "A", 2), nil])
        lines[4] = row(5, .covered)
        XCTAssertEqual(TraitRules.panel(lines), [row(1, .gold, "A", 2)])
        // Nothing but the empty part: the panel is there without lines.
        XCTAssertEqual(TraitRules.panel(nine([])), [])
        var tooltip = nine([])
        tooltip[3] = row(4, .covered)
        XCTAssertEqual(TraitRules.panel(tooltip), [])
    }

    func testPanelRejectsAnUncoveredLineBelowAnEmptyLine() {
        var lines = nine([row(1, .gold, "A", 2), nil])
        lines[5] = row(6, .off, "B", 1)
        XCTAssertNil(TraitRules.panel(lines))
    }

    func testPanelRejectsAnActiveLineBelowAnOffLine() {
        XCTAssertNil(TraitRules.panel(nine([row(1, .off, "A", 1), row(2, .bronze, "B", 2)])))
        XCTAssertNil(TraitRules.panel(nine([row(1, .off, "A", 1), row(2, .covered), row(3, .other, "B", 2)])))
        // Covered lines do not matter, and off after active is normal.
        XCTAssertNotNil(TraitRules.panel(nine([row(1, .gold, "A", 3), row(2, .covered), row(3, .off, "B", 1)])))
        XCTAssertNotNil(TraitRules.panel(nine([row(1, .off, "A", 1), row(2, .covered), row(3, .off, "B", 1)])))
    }

    func testPanelOfOnlyCoveredLinesAboveTheEmptyPartIsNotThePanel() {
        XCTAssertNil(TraitRules.panel(nine([row(1, .covered), row(2, .covered), nil])))
    }

    func testPanelClearsTheSecondOfTwoEqualNames() {
        let r = TraitRules.panel(nine([row(1, .gold, "A", 4), row(2, .silver, "A", 2), row(3, .off, "B", 1)]))
        XCTAssertEqual(r, [row(1, .gold, "A", 4), row(2, .silver, nil, nil), row(3, .off, "B", 1)])
    }

    func testDescribe() {
        let rows = [
            row(1, .unique, "작곡가", 1), row(2, .silver, "K/DA", 12), row(3, .bronze, "경호대", 3),
            row(4, .off, "매니저", 1), row(5, .off, "안무가", 1), row(6, .covered), row(7, .covered), row(8, .covered),
        ]
        XCTAssertEqual(TraitRules.describe(rows), [
            "시너지: 작곡가 1 (고유), K/DA 12 (실버), 경호대 3 (브론즈)",
            "시너지(비활성): 매니저 1, 안무가 1",
            "시너지 일부가 가려져 3줄을 읽지 못했습니다.",
        ])
        XCTAssertEqual(TraitRules.describe([]), [])
        XCTAssertEqual(TraitRules.describe([row(1, .gold, "A", 6), row(2, .other, "B", 2)]), ["시너지: A 6 (골드), B 2 (활성)"])
        XCTAssertEqual(TraitRules.describe([row(1, .off, "A", 1)]), ["시너지(비활성): A 1"])
        XCTAssertEqual(TraitRules.describe([row(1, .covered)]), ["시너지 일부가 가려져 1줄을 읽지 못했습니다."])
        XCTAssertEqual(
            TraitRules.describe([row(1, .bronze, nil, nil), row(2, .off, nil, 1), row(3, .off, "C", nil)]),
            ["시너지: ? ? (브론즈)", "시너지(비활성): ? 1, C ?"])
    }
}

final class TraitVoteTests: XCTestCase {
    func testNameVoteNeedsThreeEqualTexts() {
        XCTAssertEqual(TraitRules.vote(["A", "A", "A", nil, nil, nil, nil]), "A")
        XCTAssertEqual(TraitRules.vote(["A", nil, "B", "A", "C", "A", "B"]), "A")
        XCTAssertNil(TraitRules.vote(["A", "A", "B", "B", "C", nil, nil]))
        XCTAssertNil(TraitRules.vote(["A", "B", "C", nil, nil, nil, nil]))
        XCTAssertNil(TraitRules.vote([]))
        XCTAssertNil(TraitRules.vote(["A", "A", "A", "A", "A", "A", "A"].map { _ in nil }))
        XCTAssertNil(TraitRules.vote(["", "", nil, "A", nil, nil, nil]), "one text is not enough")
    }

    func testNameVoteTakesTwoEqualTextsOnlyIfTheyAreAllThereAre() {
        XCTAssertEqual(TraitRules.vote([nil, "A", nil, nil, "A", nil, nil]), "A")
        XCTAssertNil(TraitRules.vote(["A", "A", "B", nil, nil, nil, nil]))
        XCTAssertNil(TraitRules.vote(["A", "B", nil, nil, nil, nil, nil]))
    }

    func testNameVoteStopsAtTheThirdEqualText() {
        var asked: [Int] = []
        let name = TraitRules.vote(count: 7) { i in
            asked.append(i)
            return "A"
        }
        XCTAssertEqual(name, "A")
        XCTAssertEqual(asked, [0, 1, 2])
    }

    func testNameWithAParenthesisIsNil() {
        XCTAssertNil(TraitRules.vote(["A(1)", "A(1)", "A(1)", nil, nil, nil, nil]))
        XCTAssertNil(TraitRules.vote(["A)", nil, nil, "A)", nil, nil, nil]))
    }

    func testCountVote() {
        func vote(_ values: [Int?], active: Bool = true) -> Int? {
            TraitRules.countVote(layouts: values.count, active: active) { values[$0] }
        }
        XCTAssertEqual(vote([3, nil, 3, nil, nil, nil]), 3)
        XCTAssertEqual(vote([2, 3, 3, nil]), 3)
        XCTAssertEqual(vote([nil, nil, 5, nil, nil, nil]), 5, "a single value is taken if it is the only one")
        XCTAssertNil(vote([2, 3, nil, nil]))
        XCTAssertNil(vote([nil, nil, nil]))
        XCTAssertEqual(vote([4, nil, 4], active: false), 4)
        XCTAssertNil(vote([7, 7, 7], active: false), "an inactive count above 4 is dropped")
        XCTAssertEqual(vote([7, 2, nil], active: false), 2)
        XCTAssertEqual(vote([9, 9], active: true), 9)
    }

    func testNewTierColours() {
        let line = (0, 0, 0)
        XCTAssertEqual(TraitRules.tier(fill: (158, 111, 75), out: (64, 41, 28), line: line), .bronze)
        XCTAssertEqual(TraitRules.tier(fill: (149, 124, 63), out: (54, 44, 20), line: line), .gold)
        XCTAssertNotEqual(TraitRules.tier(fill: (149 + 10, 124, 63), out: (54, 44, 20), line: line), .gold)
        XCTAssertNotEqual(TraitRules.tier(fill: (149, 124, 63), out: (54, 44, 20 + 9), line: line), .gold)
        XCTAssertNotEqual(TraitRules.tier(fill: (158 + 11, 111, 75), out: (64, 41, 28), line: line), .bronze)
    }

    func testSecondPageBadge() {
        XCTAssertFalse(TraitRules.isSecondPage(badge: (27, 37, 38)))
        XCTAssertFalse(TraitRules.isSecondPage(badge: (31, 41, 34)))
        XCTAssertTrue(TraitRules.isSecondPage(badge: (32, 37, 38)))
        XCTAssertTrue(TraitRules.isSecondPage(badge: (120, 120, 120)))
    }

    func testSettleNamesDropsALoneNameNearACommonOne() {
        func frame(_ names: String...) -> [TraitRow] {
            names.enumerated().map { TraitRow(slot: $0.offset + 1, tier: .gold, name: $0.element, count: 2) }
        }
        let frames = [
            frame("True Damage", "Solo"), frame("True Damage", "Pair"), frame("True Damage", "Pair"),
            frame("True Damaqe", "Other"), frame("Damage", "True Damage"),
        ]
        let out = TraitRules.settleNames(frames)
        XCTAssertEqual(out[3][0].name, nil, "edit distance 1")
        XCTAssertEqual(out[3][0].tier, .gold)
        XCTAssertEqual(out[3][0].count, 2)
        XCTAssertEqual(out[4][0].name, nil, "contained in the common name")
        XCTAssertEqual(out[4][1].name, "True Damage")
        XCTAssertEqual(out[0][1].name, "Solo", "no common name near it")
        XCTAssertEqual(out[3][1].name, "Other")
        XCTAssertEqual(out[1][1].name, "Pair", "two screenshots are not a lone name")
        XCTAssertEqual(out[0][0].name, "True Damage")
        // A lone name is never replaced, and two screenshots of the common name are not enough.
        XCTAssertEqual(TraitRules.settleNames([frame("A1"), frame("A1"), frame("A")])[2][0].name, "A")
    }

    func testSettleNamesDropsALoneNameNextToACoveredLine() {
        let cut = [
            TraitRow(slot: 1, tier: .gold, name: "Far", count: 3), TraitRow(slot: 2, tier: .gold, name: "Above", count: 2),
            TraitRow(slot: 3, tier: .covered), TraitRow(slot: 4, tier: .off, name: "Known", count: 1),
        ]
        let other = [TraitRow(slot: 1, tier: .off, name: "Known", count: 1)]
        let out = TraitRules.settleNames([cut, other])
        XCTAssertEqual(out[0][0].name, "Far", "not next to the covered line")
        XCTAssertNil(out[0][1].name)
        XCTAssertEqual(out[0][1].count, 2)
        XCTAssertEqual(out[0][3].name, "Known", "another screenshot confirms it")
    }
}

final class TraitImageTests: XCTestCase {
    /// A picture with a dark ground and bright boxes (x, y from the top, width, height).
    private func picture(_ w: Int, _ h: Int, ground: Int = 40, boxes: [(Int, Int, Int, Int)], bright: Int = 230) -> CGImage {
        let c = ImageTools.canvas(w, h)
        c.setFillColor(gray: CGFloat(ground) / 255, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(gray: CGFloat(bright) / 255, alpha: 1)
        for b in boxes { c.fill(CGRect(x: b.0, y: h - b.1 - b.3, width: b.2, height: b.3)) }
        return c.makeImage()!
    }

    func testOneBarIsA1AndTwoBarsAre11() {
        XCTAssertEqual(TraitReader.bars(in: picture(29, 30, boxes: [(12, 6, 3, 18)]), active: true), 1)
        XCTAssertEqual(TraitReader.bars(in: picture(29, 30, boxes: [(8, 6, 3, 18), (16, 6, 3, 18)]), active: true), 11)
        // The inactive crop has shorter digits.
        XCTAssertEqual(TraitReader.bars(in: picture(14, 21, boxes: [(6, 3, 2, 14)]), active: false), 1)
        XCTAssertEqual(TraitReader.bars(in: picture(14, 21, boxes: [(3, 3, 2, 14), (8, 3, 2, 14)]), active: false), 11)
    }

    func testOtherShapesAreNotBars() {
        // Too wide, too short, too many, at the edge, or too little contrast.
        XCTAssertNil(TraitReader.bars(in: picture(29, 30, boxes: [(10, 6, 9, 18)]), active: true))
        XCTAssertNil(TraitReader.bars(in: picture(29, 30, boxes: [(12, 6, 3, 10)]), active: true))
        XCTAssertNil(TraitReader.bars(in: picture(29, 30, boxes: [(4, 6, 3, 18), (12, 6, 3, 18), (20, 6, 3, 18)]), active: true))
        XCTAssertNil(TraitReader.bars(in: picture(29, 30, boxes: [(0, 6, 3, 18)]), active: true))
        XCTAssertNil(TraitReader.bars(in: picture(29, 30, boxes: [(12, 6, 3, 18)], bright: 60), active: true))
        XCTAssertNil(TraitReader.bars(in: picture(29, 30, boxes: []), active: true))
        // An active bar is too tall for an inactive crop.
        XCTAssertNil(TraitReader.bars(in: picture(14, 21, boxes: [(6, 1, 2, 19)]), active: false))
    }

    func testInkShowsGlyphsForTheOcrPath() {
        XCTAssertEqual(TraitReader.ink(in: picture(29, 30, boxes: [(8, 6, 8, 18)]), active: true).glyphs.count, 1)
        XCTAssertTrue(TraitReader.ink(in: picture(29, 30, boxes: [(0, 6, 8, 18)]), active: true).glyphs.isEmpty)
        XCTAssertTrue(TraitReader.ink(in: picture(29, 30, boxes: [(8, 6, 8, 5)]), active: true).glyphs.isEmpty)
        XCTAssertTrue(TraitReader.ink(in: picture(29, 30, boxes: []), active: true).glyphs.isEmpty)
    }

    func testASmallWindowGivesNoReading() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tftrec-small-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = picture(1280, 752, boxes: [])
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        XCTAssertNil(try HUDReader().traits(frameAt: url))
    }

    func testRepeatedDigits() {
        XCTAssertEqual(TraitReader.repeated("3 3 3 3 3", copies: 5), 3)
        XCTAssertEqual(TraitReader.repeated("1212 12", copies: 3), 12)
        XCTAssertEqual(TraitReader.repeated("!!!", copies: 3), 1)
        XCTAssertEqual(TraitReader.repeated("l l l", copies: 3), 1)
        XCTAssertNil(TraitReader.repeated("000", copies: 3))
        XCTAssertNil(TraitReader.repeated("333 4", copies: 3))
        XCTAssertNil(TraitReader.repeated("", copies: 3))
    }

    /// Fills a block with a colour. `x`, `y` and sizes are pixels of the 2560x1504 window.
    func testPanelRegionOfAnotherSizeIsScaledToTheReference() throws {
        func block(width: Int, height: Int) -> CGImage {
            let scale = Double(width) / 2560
            let bar = Double(height) - Double(width) * 9 / 16
            let c = ImageTools.canvas(width, height)
            c.setFillColor(gray: 0, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: width, height: height))
            c.setFillColor(red: 200 / 255, green: 100 / 255, blue: 50 / 255, alpha: 1)
            let top = bar + (430 - 64) * scale
            c.fill(CGRect(x: 84 * scale, y: Double(height) - top - 40 * scale, width: 20 * scale, height: 40 * scale))
            return c.makeImage()!
        }
        for (w, h) in [(2560, 1504), (1280, 752), (1920, 1128)] {
            let panel = try XCTUnwrap(TraitReader.panel(of: block(width: w, height: h)), "\(w)x\(h)")
            let m = panel.mean(91, 443, 5, 10)
            XCTAssertEqual(m.0, 200, accuracy: 3, "\(w)x\(h)")
            XCTAssertEqual(m.1, 100, accuracy: 3)
            XCTAssertEqual(m.2, 50, accuracy: 3)
            let outside = panel.mean(150, 443, 5, 10)
            XCTAssertEqual(outside.0, 0, accuracy: 3)
        }
    }
}

// MARK: - Store and analyzer

extension AnalyzerTests {
    /// An analyzed match with a planning key frame in rounds 2, 3 and 4. Returns their times.
    func traitMatch(answer: Bool = true) throws -> (Store, FakeReader, ScreenAnalyzer, [Int64]) {
        let store = try makeMatch2()
        let reader = FakeReader()
        var planningFrames: [Int64] = []
        for n in 2...4 {
            let at = planning(n) - 500
            planningFrames.append(at)
            try addFrame(reader, at: at, HUDReading(level: 3))
            try addFrame(reader, at: at - 5000, HUDReading(level: 3))
        }
        let a = analyzer(store, reader)
        a.now = { self.endedAt + 5000 }
        guard case .analyzed(let report) = a.analyze(matchId: matchId), report.state == "done" else {
            XCTFail("analysis")
            return (store, reader, a, planningFrames)
        }
        let keys = Set(try store.keyFrames(matchId: matchId).filter { $0.reason == "planning" }.map(\.at))
        XCTAssertEqual(keys, Set(planningFrames))
        if answer {
            for (i, at) in planningFrames.enumerated() {
                reader.setTraits("\(at).heic", i == 2 ? nil : [TraitRow(slot: 1, tier: .gold, name: "T\(i)", count: i + 2)])
            }
        }
        return (store, reader, a, planningFrames)
    }

    func testReadTraitsReadsOnlyPlanningFramesAndWritesTheScan() throws {
        let (store, reader, a, times) = try traitMatch()
        XCTAssertEqual(try store.traitsPending(), [matchId])
        XCTAssertEqual(a.readTraits(matchId: matchId), .read(frames: 2))
        XCTAssertEqual(reader.traitCount, 3, "the other frames are not read")
        XCTAssertEqual(try store.traits(matchId: matchId).map(\.at), [times[0], times[1]])
        XCTAssertEqual(try store.traits(matchId: matchId).map(\.row.name), ["T0", "T1"])
        XCTAssertEqual(try store.traitsPending(), [])
        XCTAssertEqual(existingFrames().count, 6, "no file is deleted")
    }

    func testReadTraitsWorksForACleanedMatch() throws {
        let (store, _, a, times) = try traitMatch()
        a.now = { self.endedAt + 61 * 60_000 }
        guard case .cleaned(let deleted, _) = a.cleanup(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(deleted, 3)
        let before = existingFrames()
        XCTAssertEqual(before, Set(times.map { "\($0).heic" }))
        XCTAssertEqual(try store.traitsPending(), [matchId])
        XCTAssertEqual(a.readTraits(matchId: matchId), .read(frames: 2))
        XCTAssertEqual(existingFrames(), before)
        XCTAssertNotNil(try store.screenAnalysis(matchId: matchId)?.cleanedAt)
        XCTAssertEqual(try store.traitsPending(), [])
    }

    func testReadTraitsStopsOnRequestAndWritesNothing() throws {
        let (store, reader, a, _) = try traitMatch()
        XCTAssertEqual(a.readTraits(matchId: matchId, shouldStop: { true }), .cancelled)
        XCTAssertEqual(reader.traitCount, 0)
        XCTAssertEqual(try store.traitsPending(), [matchId])
        // A stop request that comes while frames are read.
        let flag = StopFlag()
        for at in (try store.keyFrames(matchId: matchId)).map(\.at) {
            reader.setHook("\(at).heic") { flag.set() }
        }
        XCTAssertEqual(a.readTraits(matchId: matchId, shouldStop: { flag.isSet }), .cancelled)
        XCTAssertEqual(try store.traits(matchId: matchId).count, 0)
        XCTAssertEqual(try store.traitsPending(), [matchId])
    }

    func testReadTraitsWaitsWhileTheMatchIsNotViewable() throws {
        let (store, reader, a, times) = try traitMatch()
        try store.addEvent(matchId: matchId, at: endedAt + 500, kind: "phase", subject: "planning")
        XCTAssertEqual(a.readTraits(matchId: matchId), .notDue)
        XCTAssertEqual(reader.traitCount, 0)
        XCTAssertEqual(a.readTraits(matchId: "../x"), .notDue)
        XCTAssertEqual(a.readTraits(matchId: "nope"), .notDue)
        XCTAssertEqual(try store.traits(matchId: matchId).count, 0)
        XCTAssertFalse(times.isEmpty)
    }

    func testReadTraitsWritesAnEmptyScanWithoutFramesOrFolder() throws {
        let store = try makeMatch2()
        let reader = FakeReader()
        let a = analyzer(store, reader)
        let analysis = ScreenAnalysisRow(
            matchId: matchId, analyzedAt: 5, readerVersion: 7, state: "done", frames: 0, hudFrames: 0, stageMismatch: 0,
            verified: true, matchEndedAt: endedAt)
        try store.writeScreenResult(ScreenResult(analysis: analysis))
        XCTAssertEqual(try store.traitsPending(), [matchId])
        // No frames folder at all.
        XCTAssertEqual(a.readTraits(matchId: matchId), .read(frames: 0))
        XCTAssertEqual(try store.traitsPending(), [])
        // An empty folder, after a new analysis.
        try store.writeScreenResult(ScreenResult(analysis: analysis))
        XCTAssertEqual(try store.traitsPending(), [matchId])
        try FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)
        XCTAssertEqual(a.readTraits(matchId: matchId), .read(frames: 0))
        XCTAssertEqual(try store.traitsPending(), [])
        // A match without a finished analysis is not due.
        XCTAssertEqual(a.readTraits(matchId: "other"), .notDue)
    }

    func testReadTraitsFailsWhenEveryFrameFails() throws {
        let (store, reader, a, _) = try traitMatch(answer: false)
        guard case .failed = a.readTraits(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(reader.traitCount, 3)
        XCTAssertEqual(try store.traitsPending(), [matchId], "nothing written")
        // One good frame is enough: the others are skipped.
        let first = try XCTUnwrap(try store.keyFrames(matchId: matchId).first { $0.reason == "planning" })
        reader.setTraits("\(first.at).heic", [TraitRow(slot: 1, tier: .off, name: "A", count: 1)])
        XCTAssertEqual(a.readTraits(matchId: matchId), .read(frames: 1))
    }

    func testReadTraitsWritesAnEmptyScanWhenNoPanelIsVisible() throws {
        let (store, reader, a, times) = try traitMatch()
        for at in times { reader.setTraits("\(at).heic", nil) }
        XCTAssertEqual(a.readTraits(matchId: matchId), .read(frames: 0))
        XCTAssertEqual(reader.traitCount, 3)
        XCTAssertEqual(try store.traits(matchId: matchId).count, 0)
        XCTAssertEqual(try store.traitsPending(), [], "the empty scan is written")
    }

    func testReadTraitsDropsALoneMisreadName() throws {
        let (store, reader, a, times) = try traitMatch()
        for (i, at) in times.enumerated() {
            let name = i == 2 ? "True Damaqe" : "True Damage"
            reader.setTraits("\(at).heic", [TraitRow(slot: 1, tier: .gold, name: name, count: 3)])
        }
        // Three screenshots do not make "True Damage" common in this match: two do not. Add a fourth.
        let extra = planning(5) - 500
        try addFrame(reader, at: extra, HUDReading(level: 3))
        guard case .analyzed = a.analyze(matchId: matchId) else { return XCTFail() }
        reader.setTraits("\(extra).heic", [TraitRow(slot: 1, tier: .gold, name: "True Damage", count: 3)])
        XCTAssertEqual(a.readTraits(matchId: matchId), .read(frames: 4))
        XCTAssertEqual(try store.traits(matchId: matchId).map(\.row.name), ["True Damage", "True Damage", nil, "True Damage"])
        XCTAssertEqual(try store.traits(matchId: matchId).map(\.row.count), [3, 3, 3, 3])
    }

    func testReadTraitsSkipsFramesOfAnUnsupportedSize() throws {
        let (store, reader, a, times) = try traitMatch()
        reader.setFit("\(times[0]).heic", .unsupported)
        XCTAssertEqual(a.readTraits(matchId: matchId), .read(frames: 1))
        XCTAssertEqual(try store.traits(matchId: matchId).map(\.at), [times[1]])
        // Only unsupported frames: an empty scan.
        reader.setFit("\(times[1]).heic", .unsupported)
        reader.setFit("\(times[2]).heic", .unsupported)
        XCTAssertEqual(a.readTraits(matchId: matchId), .read(frames: 0))
        XCTAssertEqual(try store.traits(matchId: matchId).count, 0)
    }

    func testReanalysisRemovesTheTraitRows() throws {
        let (store, _, a, _) = try traitMatch()
        XCTAssertEqual(a.readTraits(matchId: matchId), .read(frames: 2))
        XCTAssertEqual(try store.traits(matchId: matchId).count, 2)
        guard case .analyzed = a.analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(try store.traits(matchId: matchId).count, 0)
        XCTAssertEqual(try store.traitsPending(), [matchId])
    }

    func testWriteTraitsRefusesAnOutdatedAnalysis() throws {
        let (store, _, _, times) = try traitMatch()
        let analyzedAt = try XCTUnwrap(try store.screenAnalysis(matchId: matchId)).analyzedAt
        let rows = [(at: times[0], row: TraitRow(slot: 1, tier: .gold, name: "A", count: 2))]
        XCTAssertFalse(try store.writeTraits(matchId: matchId, analyzedAt: analyzedAt - 1, version: 1, rows: rows))
        XCTAssertEqual(try store.traits(matchId: matchId).count, 0)
        XCTAssertEqual(try store.traitsPending(), [matchId])
        XCTAssertTrue(try store.writeTraits(matchId: matchId, analyzedAt: analyzedAt, version: 1, rows: rows))
        XCTAssertEqual(try store.traitsPending(), [])
        // An older version of the rules is stale. A new write replaces the old rows.
        XCTAssertTrue(try store.writeTraits(matchId: matchId, analyzedAt: analyzedAt, version: 0, rows: []))
        XCTAssertEqual(try store.traitsPending(), [matchId])
        XCTAssertEqual(try store.traits(matchId: matchId).count, 0)
    }

    func testMatchReportPutsTheLastPanelOfARoundInThatRound() throws {
        let (store, _, _, times) = try traitMatch()
        let analyzedAt = try XCTUnwrap(try store.screenAnalysis(matchId: matchId)).analyzedAt
        let timeline = RoundTimeline(marks: try store.phaseMarks(matchId: matchId))
        let early = times[0] - 3000, late = times[0]
        XCTAssertEqual(timeline.ordinal(forEventAt: early), timeline.ordinal(forEventAt: late))
        let rows: [(at: Int64, row: TraitRow)] = [
            (early, TraitRow(slot: 1, tier: .gold, name: "Old", count: 2)),
            (late, TraitRow(slot: 1, tier: .silver, name: "New", count: 4)),
            (late, TraitRow(slot: 2, tier: .off, name: "Off", count: 1)),
            (times[1], TraitRow(slot: 1, tier: .bronze, name: "Other", count: 3)),
        ]
        XCTAssertTrue(try store.writeTraits(matchId: matchId, analyzedAt: analyzedAt, version: 1, rows: rows))
        let report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        let ordinal0 = try XCTUnwrap(timeline.ordinal(forEventAt: late))
        let ordinal1 = try XCTUnwrap(timeline.ordinal(forEventAt: times[1]))
        XCTAssertNotEqual(ordinal0, ordinal1)
        func traits(_ ordinal: Int) -> [TraitRow]? { report.rounds.first { $0.ordinal == ordinal }?.screen?.traits }
        XCTAssertEqual(traits(ordinal0), [rows[1].row, rows[2].row])
        XCTAssertEqual(traits(ordinal1), [rows[3].row])
        let none = report.rounds.filter { $0.ordinal != ordinal0 && $0.ordinal != ordinal1 }
        XCTAssertTrue(none.allSatisfy { ($0.screen?.traits ?? []).isEmpty })
    }

    func testShowHasNoTraitLinesWhenTheLastPlanningFrameOfTheRoundHasNoRows() throws {
        let (store, _, _, times) = try traitMatch()
        let analyzedAt = try XCTUnwrap(try store.screenAnalysis(matchId: matchId)).analyzedAt
        let timeline = RoundTimeline(marks: try store.phaseMarks(matchId: matchId))
        let ordinal = try XCTUnwrap(timeline.ordinal(forEventAt: times[0]))
        // A later planning frame of the same round exists. It has no rows.
        let later = times[0] + 100
        XCTAssertEqual(timeline.ordinal(forEventAt: later), ordinal)
        try store.exec("INSERT INTO key_frame(match_id, at, reason) VALUES('\(matchId)', \(later), 'planning')")
        let rows = [(at: times[0], row: TraitRow(slot: 1, tier: .gold, name: "A", count: 2))]
        XCTAssertTrue(try store.writeTraits(matchId: matchId, analyzedAt: analyzedAt, version: 1, rows: rows))
        var report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        XCTAssertEqual(report.rounds.first { $0.ordinal == ordinal }?.screen?.traits, [])
        // With rows on the later frame, those count.
        let both = rows + [(at: later, row: TraitRow(slot: 1, tier: .silver, name: "B", count: 4))]
        XCTAssertTrue(try store.writeTraits(matchId: matchId, analyzedAt: analyzedAt, version: 1, rows: both))
        report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        XCTAssertEqual(report.rounds.first { $0.ordinal == ordinal }?.screen?.traits.map(\.name), ["B"])
    }

    func testShowIgnoresTraitRowsOfAnotherAnalysis() throws {
        let (store, _, _, times) = try traitMatch()
        let analyzedAt = try XCTUnwrap(try store.screenAnalysis(matchId: matchId)).analyzedAt
        let rows = [(at: times[0], row: TraitRow(slot: 1, tier: .gold, name: "A", count: 2))]
        XCTAssertTrue(try store.writeTraits(matchId: matchId, analyzedAt: analyzedAt, version: 1, rows: rows))
        XCTAssertEqual(try store.traits(matchId: matchId).count, 1)
        try store.exec("UPDATE trait_scan SET analyzed_at = analyzed_at + 1")
        XCTAssertEqual(try store.traits(matchId: matchId).count, 0)
        let report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        XCTAssertTrue(report.rounds.allSatisfy { ($0.screen?.traits ?? []).isEmpty })
    }
}
