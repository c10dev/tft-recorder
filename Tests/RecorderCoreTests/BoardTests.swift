import CoreGraphics
import Foundation
import XCTest
@testable import RecorderCore

/// A bar that sits in the middle of a cell, `height` pixels above the cell line.
private func bar(_ cell: BoardRules.Cell, height: Int, star: Int = 1, items: Int = 0, look: Int = 100) -> UnitBar {
    let x0 = Int(cell.x.rounded()) - 41
    var b = UnitBar(x0: x0, x1: x0 + 82, y0: cell.y - height, y1: cell.y - height + 5)
    switch star {
    case 2: b.silver = 50
    case 3: (b.warm, b.warmGreenRatio) = (70, 90)
    default: b.warm = 20
    }
    b.itemSpread = (0..<3).map { $0 < items ? 50 : 0 }
    b.thumb = [Int](repeating: look, count: 240)
    return b
}

private func cell(_ area: PlacementArea, _ row: Int, _ col: Int) -> BoardRules.Cell {
    BoardRules.cells.first { $0.area == area && $0.row == row && $0.col == col }!
}

final class BoardRuleTests: XCTestCase {
    // MARK: Detection

    /// A 2560x1504 picture with green bars. `bars` are (x, top y, width, height) in image pixels.
    private func picture(_ bars: [(Int, Int, Int, Int)]) -> CGImage {
        let c = ImageTools.canvas(2560, 1504)
        c.setFillColor(red: 0.1, green: 0.1, blue: 0.2, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 2560, height: 1504))
        c.setFillColor(red: 30 / 255, green: 200 / 255, blue: 30 / 255, alpha: 1)
        for (x, y, w, h) in bars { c.fill(CGRect(x: x, y: 1504 - y - h, width: w, height: h)) }
        return c.makeImage()!
    }

    func testABarOfAnOwnUnitIsFound() throws {
        let found = try XCTUnwrap(BoardReader.bars(in: picture([(900, 700, 83, 6)])))
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual([found[0].x0, found[0].x1, found[0].y0, found[0].y1], [900, 982, 700, 705])
        XCTAssertEqual(found[0].itemSpread.count, 3)
        XCTAssertEqual(found[0].thumb.count, 240)
    }

    func testABarOfAnotherWidthIsLeftOut() throws {
        let found = try XCTUnwrap(BoardReader.bars(in: picture([(900, 700, 100, 6), (1200, 700, 79, 6), (1500, 700, 87, 6), (1800, 700, 80, 6)])))
        XCTAssertEqual(found.map(\.x0), [1800])
        // Too low, too high, or outside the board area.
        let odd = try XCTUnwrap(BoardReader.bars(in: picture([(900, 700, 83, 2), (1200, 700, 83, 13), (100, 700, 83, 6), (900, 1250, 83, 6)])))
        XCTAssertTrue(odd.isEmpty)
    }

    func testTwoBarsInOneCellAreBothDropped() throws {
        let c = cell(.board, 2, 3)
        let x = Int(c.x.rounded()) - 41, y = c.y - 125
        let found = try XCTUnwrap(BoardReader.bars(in: picture([(x - 8, y, 83, 6), (x + 6, y + 20, 83, 6)])))
        XCTAssertEqual(found.count, 2)
        XCTAssertTrue(BoardRules.place(found).isEmpty)
        // A third bar elsewhere stays.
        let other = bar(cell(.board, 1, 1), height: 125)
        XCTAssertEqual(BoardRules.place(found + [other]).map(\.col), [1])
    }

    // MARK: Cells

    func testEveryCellIsFoundAtItsOwnPlace() throws {
        XCTAssertEqual(BoardRules.cells.count, 4 * 7 + 9)
        for c in BoardRules.cells {
            let nominal = c.area == .bench ? 105 : 125
            let found = try XCTUnwrap(BoardRules.assign(bar(c, height: nominal)), "\(c.area) \(c.row) \(c.col)")
            XCTAssertEqual([found.cell.row, found.cell.col], [c.row, c.col])
            XCTAssertEqual(found.cell.area, c.area)
            XCTAssertEqual(found.height, nominal)
        }
    }

    func testRowsRunFromTheTopOfTheScreen() {
        let rows = (1...4).map { cell(.board, $0, 1).y }
        XCTAssertEqual(rows, rows.sorted())
        XCTAssertEqual(cell(.bench, 0, 1).y, 1100)
    }

    func testHeightAndDistanceRanges() {
        let c = cell(.board, 3, 4)
        XCTAssertNotNil(BoardRules.assign(bar(c, height: 80)))
        XCTAssertNotNil(BoardRules.assign(bar(c, height: 205)))
        XCTAssertNil(BoardRules.assign(bar(c, height: 79)))
        XCTAssertNil(BoardRules.assign(bar(c, height: 206)))
        var shifted = bar(c, height: 125)
        shifted.x0 += 31
        shifted.x1 += 31
        XCTAssertNil(BoardRules.assign(shifted), "a dragged unit is between cells")
        shifted.x0 -= 3
        shifted.x1 -= 3
        XCTAssertNotNil(BoardRules.assign(shifted))
        let b = cell(.bench, 0, 5)
        XCTAssertNotNil(BoardRules.assign(bar(b, height: 65)))
        XCTAssertNotNil(BoardRules.assign(bar(b, height: 150)))
        XCTAssertNil(BoardRules.assign(bar(b, height: 64)))
        XCTAssertNil(BoardRules.assign(bar(b, height: 151)))
    }

    func testStarClasses() {
        XCTAssertEqual(BoardRules.star(UnitBar(x0: 0, x1: 0, y0: 0, y1: 0, silver: 40, warm: 39)), 2)
        XCTAssertEqual(BoardRules.star(UnitBar(x0: 0, x1: 0, y0: 0, y1: 0, silver: 40, warm: 40)), 1)
        XCTAssertEqual(BoardRules.star(UnitBar(x0: 0, x1: 0, y0: 0, y1: 0, warm: 60, warmGreenRatio: 80)), 3)
        XCTAssertEqual(BoardRules.star(UnitBar(x0: 0, x1: 0, y0: 0, y1: 0, warm: 60, warmGreenRatio: 79)), 1)
        XCTAssertEqual(BoardRules.star(UnitBar(x0: 0, x1: 0, y0: 0, y1: 0, warm: 15)), 1)
        XCTAssertEqual(BoardRules.star(UnitBar(x0: 0, x1: 0, y0: 0, y1: 0, warm: 14)), 0)
    }

    // MARK: Names

    private typealias Champion = (name: String, height: Double, star: Int, items: Int, look: Int)

    /// Units for pieces at (row, col): the bar height follows the row scale, the star scale and the item row.
    private func unit(_ c: Champion, row: Int, col: Int) -> PlacedUnit {
        let rowScale = [1.0, 1.032, 1.068, 1.109][row - 1]
        let starScale = [1.0, 1.0965, 1.2][c.star - 1]
        let raw = Int((c.height * rowScale * starScale + (c.items > 0 ? 30 : 0)).rounded())
        return PlacedUnit(
            area: .board, row: row, col: col, height: raw, star: c.star,
            itemSpread: (0..<3).map { $0 < c.items ? 50 : 0 }, thumb: [Int](repeating: c.look, count: 240))
    }

    private func piece(_ c: Champion) -> BoardPiece {
        BoardPiece(championName: c.name, itemNames: (0..<c.items).map { "I\($0)" }, starLevel: c.star)
    }

    private let alpha: Champion = ("DA_Alpha19", 100, 1, 0, 40)
    private let delta: Champion = ("DA_Delta19", 112, 1, 0, 90)
    private let beta: Champion = ("DA_Beta19", 110, 2, 1, 140)
    private let gamma: Champion = ("DA_Gamma19", 120, 1, 2, 190)

    /// Frames of one match where alpha and delta differ by height only.
    private func match() -> (frames: [SolverFrame], expected: [[String]]) {
        let all = [alpha, delta, beta, gamma]
        var frames: [SolverFrame] = [], expected: [[String]] = []
        for f in 0..<8 {
            // Another order and other rows in each frame.
            let order = (0..<4).map { all[($0 + f) % 4] }
            var units: [PlacedUnit] = []
            for (i, c) in order.enumerated() { units.append(unit(c, row: (i + f) % 4 + 1, col: i + 1)) }
            frames.append(SolverFrame(units: units, board: all.map(piece)))
            expected.append(order.map(\.name))
        }
        return (frames, expected)
    }

    func testNamesFromHeightItemsAndStars() {
        let (frames, expected) = match()
        let names = BoardRules.names(frames)
        for f in frames.indices {
            XCTAssertEqual(names[f].map { $0?.name }, expected[f], "frame \(f)")
        }
        // The star is the star of the snapshot piece.
        XCTAssertEqual(names[0].compactMap { $0 }.first { $0.name == "DA_Beta19" }?.star, 2)
        // The same input gives the same answer.
        XCTAssertEqual(BoardRules.names(frames).map { $0.map { $0?.name } }, names.map { $0.map { $0?.name } })
    }

    func testAFrameWithAnotherCountHasNoNames() {
        var (frames, expected) = match()
        var odd = frames[0]
        odd.units.removeLast()
        frames.append(odd)
        frames.append(SolverFrame(units: [], board: frames[0].board))
        let names = BoardRules.names(frames)
        XCTAssertEqual(names[8].count, 3)
        XCTAssertTrue(names[8].allSatisfy { $0 == nil })
        XCTAssertTrue(names[9].isEmpty)
        for f in 0..<8 { XCTAssertEqual(names[f].map { $0?.name }, expected[f]) }
    }

    func testAFrameWithoutASnapshotBoardHasNoNames() {
        var (frames, _) = match()
        frames[3].board = []
        let names = BoardRules.names(frames)
        XCTAssertTrue(names[3].allSatisfy { $0 == nil })
        XCTAssertTrue(names[2].allSatisfy { $0 != nil })
    }

    func testAPieceOfFourStarsKeepsItsFrameOutOfTheSolver() {
        var (frames, expected) = match()
        frames[5].board[0].starLevel = 4
        let names = BoardRules.names(frames)
        XCTAssertTrue(names[5].allSatisfy { $0 == nil })
        for f in [0, 1, 2, 3, 4, 6, 7] { XCTAssertEqual(names[f].map { $0?.name }, expected[f], "frame \(f)") }
        frames[5].board[0].starLevel = 0
        XCTAssertTrue(BoardRules.names(frames)[5].allSatisfy { $0 == nil })
    }

    func testMoreUnitsThanTheSolverTakesHaveNoNames() {
        let many = (0..<13).map { PlacedUnit(area: .board, row: 1, col: $0 % 7 + 1, height: 120, star: 1, itemSpread: [0, 0, 0], thumb: [Int](repeating: 0, count: 240)) }
        let board = (0..<13).map { BoardPiece(championName: "DA_X\($0)", itemNames: [], starLevel: 1) }
        let names = BoardRules.names([SolverFrame(units: many, board: board)])
        XCTAssertTrue(names[0].allSatisfy { $0 == nil })
    }

    func testAHeightThatFitsNoChampionGivesNoName() {
        var (frames, _) = match()
        // A unit that is 20 px too tall for any champion of its place.
        frames[2].units[0].height += 20
        let names = BoardRules.names(frames)
        XCTAssertNil(names[2][0])
    }

    /// The frames of `match()` and a fifth champion that stands in the first `count` frames only.
    private func matchWithRareChampion(frames count: Int) -> (frames: [SolverFrame], expected: [[String]]) {
        let rare: Champion = ("DA_Epsilon19", 130, 1, 0, 240)
        var (frames, expected) = match()
        for f in 0..<count {
            frames[f].units.append(unit(rare, row: 2, col: 7))
            frames[f].board.append(piece(rare))
            expected[f].append(rare.name)
        }
        return (frames, expected)
    }

    func testAChampionThatFitsInTwoFramesOnlyHasNoName() {
        let (frames, expected) = matchWithRareChampion(frames: 2)
        let names = BoardRules.names(frames)
        for f in frames.indices {
            let shown = names[f].map { $0?.name }
            XCTAssertEqual(shown.filter { $0 == "DA_Epsilon19" }.count, 0, "frame \(f)")
            XCTAssertEqual(shown.compactMap { $0 }, expected[f].filter { $0 != "DA_Epsilon19" }, "frame \(f)")
        }
        XCTAssertNil(names[0].last!)
    }

    func testAChampionThatFitsInThreeFramesHasAName() {
        let (frames, expected) = matchWithRareChampion(frames: 3)
        let names = BoardRules.names(frames)
        for f in frames.indices { XCTAssertEqual(names[f].map { $0?.name }, expected[f], "frame \(f)") }
    }

    func testNoFramesNoNames() {
        XCTAssertTrue(BoardRules.names([]).isEmpty)
    }

    // MARK: Output

    func testDescribeFollowsTheExample() {
        let rows = [
            PlacementRow(area: .board, row: 1, col: 1, name: "DA_Jax19", star: 1),
            PlacementRow(area: .board, row: 1, col: 2, name: "DA_Lillia19", star: 1),
            PlacementRow(area: .board, row: 4, col: 1, name: "DA_19_Ahri", star: 1),
            PlacementRow(area: .board, row: 4, col: 2),
            PlacementRow(area: .board, row: 4, col: 3, name: "DA_Neeko19", star: 1),
            PlacementRow(area: .bench, row: 0, col: 1),
            PlacementRow(area: .bench, row: 0, col: 2),
        ]
        XCTAssertEqual(BoardRules.describe(rows), [
            "배치 (위가 앞줄, ?: 이름 모름):",
            "   Jax      Lillia   .        .        .        .        .",
            "       .        .        .        .        .        .        .",
            "   .        .        .        .        .        .        .",
            "       Ahri     ?        Neeko    .        .        .        .",
            "대기석: ■ ■ □ □ □ □ □ □ □",
        ])
    }

    func testDescribeWithoutNamesMarksTheTakenCells() {
        let rows = [
            PlacementRow(area: .board, row: 1, col: 1),
            PlacementRow(area: .board, row: 1, col: 7),
            PlacementRow(area: .board, row: 4, col: 3),
            PlacementRow(area: .bench, row: 0, col: 2),
        ]
        XCTAssertEqual(BoardRules.describe(rows), [
            "배치 (위가 앞줄, ●: 유닛):",
            "   ●        .        .        .        .        .        ●",
            "       .        .        .        .        .        .        .",
            "   .        .        .        .        .        .        .",
            "       .        .        ●        .        .        .        .",
            "대기석: □ ■ □ □ □ □ □ □ □",
        ])
    }

    func testDescribeKeepsTheNameFormatWhenOneRowHasAName() {
        let rows = [
            PlacementRow(area: .board, row: 1, col: 1, name: "DA_Jax19", star: 1),
            PlacementRow(area: .board, row: 1, col: 2),
        ]
        let lines = BoardRules.describe(rows)
        XCTAssertEqual(lines[0], "배치 (위가 앞줄, ?: 이름 모름):")
        XCTAssertEqual(lines[1], "   Jax      ?        .        .        .        .        .")
    }

    func testDescribeShowsStarsAndKeepsTheCellWidth() {
        let rows = [
            PlacementRow(area: .board, row: 1, col: 1, name: "DA_Neeko19", star: 2),
            PlacementRow(area: .board, row: 1, col: 2, name: "DA_Malzahar19", star: 3),
            PlacementRow(area: .board, row: 1, col: 3, name: "DA_Malzahar19", star: 1),
            PlacementRow(area: .board, row: 1, col: 4, name: "DA_TwistedFate19"),
        ]
        let line = BoardRules.describe(rows)[1]
        XCTAssertEqual(line, "   Neeko★2  Malzah★3 Malzahar TwistedF .        .        .")
        // A row with a full name in the last cell is not padded after it.
        let last = BoardRules.describe([PlacementRow(area: .board, row: 3, col: 7, name: "DA_Jax19")])[3]
        XCTAssertEqual(last, "   .        .        .        .        .        .        Jax")
    }

    func testDisplayNameDropsPrefixesAndSetNumber() {
        XCTAssertEqual(displayName("DA_Ahri19"), "Ahri")
        XCTAssertEqual(displayName("DA_19_Ahri"), "Ahri")
        XCTAssertEqual(displayName("DA_19_Ahri19"), "Ahri")
        XCTAssertEqual(displayName("DA_Component_ChainVest"), "Component_ChainVest")
        XCTAssertEqual(displayName("DA_19"), "DA_19")
        XCTAssertEqual(displayName("19_"), "19_")
        XCTAssertEqual(displayName("Ahri"), "Ahri")
    }

    func testDescribeOfNothingIsEmpty() {
        XCTAssertEqual(BoardRules.describe([]), [])
    }

    func testDescribeWithOnlyBenchRowsShowsAnEmptyBoard() {
        let lines = BoardRules.describe([PlacementRow(area: .bench, row: 0, col: 9)])
        XCTAssertEqual(lines.count, 6)
        XCTAssertEqual(lines[5], "대기석: □ □ □ □ □ □ □ □ ■")
        XCTAssertTrue(lines[1].allSatisfy { " .".contains($0) })
    }

    func testGeneratorIsSeededAndInRange() {
        var a = SeededGenerator(seed: 1), b = SeededGenerator(seed: 1)
        for _ in 0..<50 {
            let n = a.below(7)
            XCTAssertEqual(n, b.below(7))
            XCTAssertTrue((0..<7).contains(n))
            let u = a.unit()
            XCTAssertEqual(u, b.unit())
            XCTAssertTrue((0..<1).contains(u))
        }
    }
}

// MARK: - Store and analyzer

extension AnalyzerTests {
    private func snapshotRaw(_ pieces: [(String, Int, Int)]) -> String {
        let list = pieces.map { "{\"championName\":\"\($0.0)\",\"starLevel\":\($0.1),\"itemNames\":[\((0..<$0.2).map { "\"I\($0)\"" }.joined(separator: ","))]}" }
        return "{\"gameId\":9,\"statsBlock\":{\"players\":[{\"PUUID\":\"me\",\"health\":50,\"boardPieces\":[\(list.joined(separator: ","))]}]}}"
    }

    /// Bars of two units (a 1 star unit without items, a 2 star unit with one item) and a bench unit.
    private func twoUnits(_ a: (Int, Int), _ b: (Int, Int), bench: Int? = nil) -> [UnitBar] {
        let rowScale = [1.0, 1.032, 1.068, 1.109]
        let heightA = Int((100 * rowScale[a.0 - 1]).rounded())
        let heightB = Int((110 * 1.0965 * rowScale[b.0 - 1] + 30).rounded())
        var bars = [
            bar(cell(.board, a.0, a.1), height: heightA, star: 1, items: 0, look: 40),
            bar(cell(.board, b.0, b.1), height: heightB, star: 2, items: 1, look: 140),
        ]
        if let bench { bars.append(bar(cell(.bench, 0, bench), height: 105)) }
        return bars
    }

    /// An analyzed match with a planning key frame in rounds 2, 3, 4 and 5, a snapshot of each, and a second
    /// match with a snapshot (so that my account is known). A name needs three frames, so four have units.
    /// Returns the times of the key frames.
    func placementMatch(withMe: Bool = true, answer: Bool = true) throws -> (Store, FakeReader, ScreenAnalyzer, [Int64]) {
        var (store, reader, a, times) = try traitMatch(answer: false)
        let extra = planning(5) - 500
        try addFrame(reader, at: extra, HUDReading(level: 3))
        guard case .analyzed = a.analyze(matchId: matchId) else { throw XCTSkip("analysis failed") }
        times.append(extra)
        let raw = snapshotRaw([("DA_Alpha19", 1, 0), ("DA_Beta19", 2, 1)])
        for (i, at) in times.enumerated() {
            _ = try store.saveSnapshot(matchId: matchId, at: at, gameSeconds: nil, sha256: "s\(i)", rawJSON: raw, queueType: nil, setName: nil)
        }
        if withMe {
            _ = try store.saveSnapshot(matchId: "556", at: 1, gameSeconds: nil, sha256: "other", rawJSON: raw, queueType: nil, setName: nil)
        }
        if answer {
            reader.setUnits("\(times[0]).heic", twoUnits((1, 1), (2, 3), bench: 4))
            reader.setUnits("\(times[1]).heic", twoUnits((1, 2), (3, 3)))
            reader.setUnits("\(times[2]).heic", twoUnits((4, 5), (2, 6)))
            reader.setUnits("\(times[3]).heic", twoUnits((2, 2), (4, 4)))
        }
        return (store, reader, a, times)
    }

    func testReadPlacementWithNamesOffStoresNoNameAndNoStar() throws {
        XCTAssertTrue(BoardRules.storesNames, "names are on by default")
        let (store, _, a, _) = try placementMatch()
        a.storesNames = false
        XCTAssertEqual(a.readPlacement(matchId: matchId), .read(frames: 4))
        let rows = try store.placements(matchId: matchId)
        XCTAssertEqual(rows.count, 9)
        XCTAssertTrue(rows.allSatisfy { $0.row.name == nil && $0.row.star == nil })
        XCTAssertEqual(try store.rows("SELECT COUNT(*) FROM placement WHERE name IS NOT NULL OR star IS NOT NULL") { $0.int(0) }, [0])
    }

    func testReadPlacementWritesCellsAndNames() throws {
        let (store, reader, a, times) = try placementMatch()
        XCTAssertEqual(try store.placementPending(), [matchId])
        XCTAssertEqual(a.readPlacement(matchId: matchId), .read(frames: 4))
        XCTAssertEqual(reader.unitCount, 4, "the other frames are not read")
        let rows = try store.placements(matchId: matchId)
        XCTAssertEqual(rows.map(\.at), [times[0], times[0], times[0]] + [times[1], times[1], times[2], times[2], times[3], times[3]])
        let first = rows.filter { $0.at == times[0] }.map(\.row)
        XCTAssertEqual(first, [
            PlacementRow(area: .bench, row: 0, col: 4),
            PlacementRow(area: .board, row: 1, col: 1, name: "DA_Alpha19", star: 1),
            PlacementRow(area: .board, row: 2, col: 3, name: "DA_Beta19", star: 2),
        ])
        XCTAssertEqual(rows.filter { $0.at == times[1] }.map(\.row.name), ["DA_Alpha19", "DA_Beta19"])
        XCTAssertEqual(rows.compactMap(\.row.name).count, 8)
        XCTAssertEqual(try store.placementPending(), [])
        XCTAssertEqual(existingFrames().count, 7, "no file is deleted")
    }

    func testReadPlacementWorksForACleanedMatch() throws {
        let (store, _, a, times) = try placementMatch()
        a.now = { self.endedAt + 61 * 60_000 }
        guard case .cleaned = a.cleanup(matchId: matchId) else { return XCTFail() }
        let before = existingFrames()
        XCTAssertEqual(before, Set(times.map { "\($0).heic" }))
        XCTAssertEqual(a.readPlacement(matchId: matchId), .read(frames: 4))
        XCTAssertEqual(existingFrames(), before)
        XCTAssertEqual(try store.placements(matchId: matchId).count, 9)
        XCTAssertNotNil(try store.screenAnalysis(matchId: matchId)?.cleanedAt)
    }

    func testReadPlacementStopsOnRequestAndWritesNothing() throws {
        let (store, reader, a, times) = try placementMatch()
        XCTAssertEqual(a.readPlacement(matchId: matchId, shouldStop: { true }), .cancelled)
        XCTAssertEqual(reader.unitCount, 0)
        XCTAssertEqual(try store.placementPending(), [matchId])
        let flag = StopFlag()
        for at in times { reader.setHook("\(at).heic") { flag.set() } }
        XCTAssertEqual(a.readPlacement(matchId: matchId, shouldStop: { flag.isSet }), .cancelled)
        XCTAssertEqual(try store.placements(matchId: matchId).count, 0)
        XCTAssertEqual(try store.placementPending(), [matchId])
    }

    func testReadPlacementWaitsWhileTheMatchIsNotViewable() throws {
        let (store, reader, a, _) = try placementMatch()
        try store.addEvent(matchId: matchId, at: endedAt + 500, kind: "phase", subject: "planning")
        XCTAssertEqual(a.readPlacement(matchId: matchId), .notDue)
        XCTAssertEqual(reader.unitCount, 0)
        XCTAssertEqual(a.readPlacement(matchId: "../x"), .notDue)
        XCTAssertEqual(a.readPlacement(matchId: "nope"), .notDue)
    }

    func testReadPlacementWritesAnEmptyScanWhenNoBoardIsVisible() throws {
        let (store, reader, a, times) = try placementMatch()
        for at in times { reader.setUnits("\(at).heic", nil) }
        XCTAssertEqual(a.readPlacement(matchId: matchId), .read(frames: 0))
        XCTAssertEqual(reader.unitCount, 4)
        XCTAssertEqual(try store.placements(matchId: matchId).count, 0)
        XCTAssertEqual(try store.placementPending(), [], "the empty scan is written")
    }

    func testReadPlacementWritesAnEmptyScanWithoutAFolder() throws {
        let store = try makeMatch2()
        let a = analyzer(store, FakeReader())
        let analysis = ScreenAnalysisRow(
            matchId: matchId, analyzedAt: 5, readerVersion: 7, state: "done", frames: 0, hudFrames: 0, stageMismatch: 0,
            verified: true, matchEndedAt: endedAt)
        try store.writeScreenResult(ScreenResult(analysis: analysis))
        XCTAssertEqual(a.readPlacement(matchId: matchId), .read(frames: 0))
        XCTAssertEqual(try store.placementPending(), [])
    }

    func testReadPlacementFailsWhenEveryFrameFails() throws {
        let (store, reader, a, times) = try placementMatch(answer: false)
        guard case .failed = a.readPlacement(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(reader.unitCount, 4)
        XCTAssertEqual(try store.placementPending(), [matchId], "nothing written")
        reader.setUnits("\(times[0]).heic", twoUnits((1, 1), (2, 3)))
        XCTAssertEqual(a.readPlacement(matchId: matchId), .read(frames: 1))
    }

    func testReadPlacementWithoutMyAccountGivesCellsOnly() throws {
        let (store, _, a, _) = try placementMatch(withMe: false)
        XCTAssertEqual(a.readPlacement(matchId: matchId), .read(frames: 4))
        let rows = try store.placements(matchId: matchId)
        XCTAssertEqual(rows.count, 9)
        XCTAssertTrue(rows.allSatisfy { $0.row.name == nil && $0.row.star == nil })
    }

    func testReadPlacementGivesCellsOnlyForAFrameWithAnotherCount() throws {
        let (store, reader, a, times) = try placementMatch()
        reader.setUnits("\(times[1]).heic", twoUnits((1, 2), (3, 3)) + [bar(cell(.board, 4, 7), height: 125)])
        XCTAssertEqual(a.readPlacement(matchId: matchId), .read(frames: 4))
        let rows = try store.placements(matchId: matchId)
        XCTAssertEqual(rows.filter { $0.at == times[1] }.count, 3)
        XCTAssertTrue(rows.filter { $0.at == times[1] }.allSatisfy { $0.row.name == nil })
        XCTAssertEqual(rows.filter { $0.at == times[0] }.compactMap(\.row.name).count, 2)
    }

    func testReanalysisRemovesThePlacementRows() throws {
        let (store, _, a, _) = try placementMatch()
        XCTAssertEqual(a.readPlacement(matchId: matchId), .read(frames: 4))
        XCTAssertEqual(try store.placements(matchId: matchId).count, 9)
        guard case .analyzed = a.analyze(matchId: matchId) else { return XCTFail() }
        XCTAssertEqual(try store.placements(matchId: matchId).count, 0)
        XCTAssertEqual(try store.placementPending(), [matchId])
        XCTAssertEqual(try store.rows("SELECT COUNT(*) FROM placement") { $0.int(0) }, [0])
        XCTAssertEqual(try store.rows("SELECT COUNT(*) FROM placement_scan") { $0.int(0) }, [0])
    }

    func testWritePlacementRefusesAnOutdatedAnalysis() throws {
        let (store, _, _, times) = try placementMatch()
        let analyzedAt = try XCTUnwrap(try store.screenAnalysis(matchId: matchId)).analyzedAt
        let rows = [(at: times[0], row: PlacementRow(area: .board, row: 1, col: 1))]
        XCTAssertFalse(try store.writePlacement(matchId: matchId, analyzedAt: analyzedAt - 1, version: 1, rows: rows))
        XCTAssertEqual(try store.placements(matchId: matchId).count, 0)
        XCTAssertEqual(try store.placementPending(), [matchId])
        XCTAssertTrue(try store.writePlacement(matchId: matchId, analyzedAt: analyzedAt, version: BoardRules.version, rows: rows))
        XCTAssertEqual(try store.placementPending(), [])
        // An older version of the rules is stale.
        XCTAssertTrue(try store.writePlacement(matchId: matchId, analyzedAt: analyzedAt, version: 0, rows: []))
        XCTAssertEqual(try store.placementPending(), [matchId])
    }

    func testAScanOfVersion1IsPending() throws {
        let (store, _, _, times) = try placementMatch()
        let analyzedAt = try XCTUnwrap(try store.screenAnalysis(matchId: matchId)).analyzedAt
        // Version 1 stored cells only.
        let rows = [(at: times[0], row: PlacementRow(area: .board, row: 1, col: 1))]
        XCTAssertTrue(try store.writePlacement(matchId: matchId, analyzedAt: analyzedAt, version: 1, rows: rows))
        XCTAssertEqual(try store.placementPending(), [matchId])
        XCTAssertEqual(BoardRules.version, 2)
    }

    func testMatchReportPutsTheLastPlacementOfARoundInThatRound() throws {
        let (store, _, _, times) = try placementMatch()
        let analyzedAt = try XCTUnwrap(try store.screenAnalysis(matchId: matchId)).analyzedAt
        let timeline = RoundTimeline(marks: try store.phaseMarks(matchId: matchId))
        let ordinal0 = try XCTUnwrap(timeline.ordinal(forEventAt: times[0]))
        let ordinal1 = try XCTUnwrap(timeline.ordinal(forEventAt: times[1]))
        let rows: [(at: Int64, row: PlacementRow)] = [
            (times[0] - 3000, PlacementRow(area: .board, row: 1, col: 1, name: "Old", star: 1)),
            (times[0], PlacementRow(area: .board, row: 2, col: 2)),
            (times[1], PlacementRow(area: .bench, row: 0, col: 3)),
        ]
        XCTAssertTrue(try store.writePlacement(matchId: matchId, analyzedAt: analyzedAt, version: 1, rows: rows))
        var report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        func placement(_ ordinal: Int) -> [PlacementRow]? { report.rounds.first { $0.ordinal == ordinal }?.screen?.placement }
        XCTAssertEqual(placement(ordinal0), [rows[1].row])
        XCTAssertEqual(placement(ordinal1), [rows[2].row])
        // A later planning frame of the same round without rows: no lines.
        let later = times[0] + 100
        try store.exec("INSERT INTO key_frame(match_id, at, reason) VALUES('\(matchId)', \(later), 'planning')")
        report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        XCTAssertEqual(placement(ordinal0), [])
        // Rows of another analysis are not shown.
        try store.exec("UPDATE placement_scan SET analyzed_at = analyzed_at + 1")
        report = try XCTUnwrap(try store.matchReport(id: matchId, mePUUID: nil))
        XCTAssertTrue(report.rounds.allSatisfy { ($0.screen?.placement ?? []).isEmpty })
    }
}
