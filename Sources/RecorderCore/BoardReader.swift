import CoreGraphics
import Foundation

// MARK: - Model

/// Where a unit stands: on the board (4 rows of 7 cells) or on the bench (9 places).
public enum PlacementArea: String, Sendable { case board, bench }

/// One unit of the own board in one screenshot. Board rows are 1...4 from the top of the screen
/// (row 1 is the front row), columns 1...7 from the left. Bench places have row 0 and columns 1...9.
/// `name` and `star` are set only when the champion is certain.
public struct PlacementRow: Equatable, Sendable {
    public var area: PlacementArea
    public var row: Int
    public var col: Int
    public var name: String?
    public var star: Int?

    public init(area: PlacementArea, row: Int, col: Int, name: String? = nil, star: Int? = nil) {
        self.area = area
        self.row = row
        self.col = col
        self.name = name
        self.star = star
    }
}

/// The green health bar of one unit and the picture data under it. Coordinates are pixels of the
/// 2560x1504 window.
public struct UnitBar: Equatable, Sendable {
    public var x0, x1, y0, y1: Int
    /// Counts of silver and warm pixels left of the bar (the star badge), and the mean green share
    /// of the warm ones in percent.
    public var silver, warm, warmGreenRatio: Int
    /// Brightness spread of the three item boxes under the bar.
    public var itemSpread: [Int]
    /// 8x10 RGB means of the body under the bar: 240 values.
    public var thumb: [Int]

    public init(
        x0: Int, x1: Int, y0: Int, y1: Int, silver: Int = 0, warm: Int = 0, warmGreenRatio: Int = 0,
        itemSpread: [Int] = [0, 0, 0], thumb: [Int] = [Int](repeating: 0, count: 240)
    ) {
        self.x0 = x0
        self.x1 = x1
        self.y0 = y0
        self.y1 = y1
        self.silver = silver
        self.warm = warm
        self.warmGreenRatio = warmGreenRatio
        self.itemSpread = itemSpread
        self.thumb = thumb
    }
}

/// A bar that sits in a cell.
public struct PlacedUnit: Equatable, Sendable {
    public var area: PlacementArea
    public var row: Int
    public var col: Int
    /// Distance in pixels from the top of the bar to the cell line.
    public var height: Int
    /// Star class from the badge: 0 unknown, 1, 2 or 3.
    public var star: Int
    public var itemSpread: [Int]
    public var thumb: [Int]
}

/// A champion that the solver is sure about.
public struct UnitName: Equatable, Sendable {
    public var name: String
    public var star: Int
}

/// A frame for the name solver: the units on the board and the pieces of the round's snapshot.
public struct SolverFrame: Sendable {
    public var units: [PlacedUnit]
    public var board: [BoardPiece]

    public init(units: [PlacedUnit], board: [BoardPiece]) {
        self.units = units
        self.board = board
    }
}

// MARK: - Rules (pure)

public enum BoardRules {
    /// Version of the placement rules. A change makes the stored placements stale.
    public static let version = 1

    /// Whether `readPlacement` stores champion names. Off: the names were not reliable on new matches, so
    /// only the taken cells are stored. The solver stays, and a test calls it directly.
    public static let storesNames = false

    // MARK: Cells

    struct Cell {
        let area: PlacementArea
        let row: Int
        let col: Int
        let x: Double
        let y: Int
    }

    /// Cell lines measured at 2560x1504: the screen y of each board row and its x of the first cell and step.
    private static let boardRows: [(y: Int, x: Double, step: Double)] = [
        (661, 747, 153.8), (755, 810, 158.7), (853, 711, 164.3), (965, 777, 170.5),
    ]
    private static let benchLine = (y: 1100, x: 570.0, step: 156.2)
    /// The cells lean: x grows by `lean` of its distance from the centre line.
    private static let centreX = 1364.0
    private static let lean = 0.038

    static let cells: [Cell] = {
        func lean(_ x: Double) -> Double { x + BoardRules.lean * (x - centreX) }
        var out: [Cell] = []
        for (r, line) in boardRows.enumerated() {
            for c in 0..<7 {
                out.append(Cell(area: .board, row: r + 1, col: c + 1, x: lean(line.x + line.step * Double(c)), y: line.y))
            }
        }
        for c in 0..<9 {
            out.append(Cell(area: .bench, row: 0, col: c + 1, x: lean(benchLine.x + benchLine.step * Double(c)), y: benchLine.y))
        }
        return out
    }()

    /// The cell of a bar and the height of the cell line below the top of the bar. The nearest cell wins.
    /// Nil if no cell is near enough: a dragged unit, or a unit off the board.
    static func assign(_ bar: UnitBar) -> (cell: PlacementRow, height: Int)? {
        let x = Double(bar.x0 + bar.x1) / 2
        var best: (score: Double, cell: Cell, height: Int)?
        for cell in cells {
            let height = cell.y - bar.y0
            let range = cell.area == .bench ? 65...150 : 80...205
            guard range.contains(height) else { continue }
            let dx = x - cell.x
            guard abs(dx) <= 30 else { continue }
            let nominal = cell.area == .bench ? 105.0 : 125.0
            let score = abs(dx) / 40 + abs(Double(height) - nominal) / 60
            if best == nil || score < best!.score { best = (score, cell, height) }
        }
        return best.map { (PlacementRow(area: $0.cell.area, row: $0.cell.row, col: $0.cell.col), $0.height) }
    }

    /// Star class of a bar from its badge: 2 is silver, 3 is warm and yellow-green, 1 is a little warm.
    static func star(_ bar: UnitBar) -> Int {
        if bar.silver >= 40, bar.silver > bar.warm { return 2 }
        if bar.warm >= 60, bar.warmGreenRatio >= 80 { return 3 }
        return bar.warm >= 15 ? 1 : 0
    }

    /// The bars that sit in a cell, in the order they were found. Two bars in one cell are both dropped.
    static func place(_ bars: [UnitBar]) -> [PlacedUnit] {
        var placed: [PlacedUnit] = []
        for bar in bars {
            guard let found = assign(bar) else { continue }
            placed.append(PlacedUnit(
                area: found.cell.area, row: found.cell.row, col: found.cell.col, height: found.height,
                star: star(bar), itemSpread: bar.itemSpread, thumb: bar.thumb))
        }
        var uses: [String: Int] = [:]
        for u in placed { uses["\(u.area.rawValue)/\(u.row)/\(u.col)", default: 0] += 1 }
        return placed.filter { uses["\($0.area.rawValue)/\($0.row)/\($0.col)"] == 1 }
    }

    // MARK: Names

    /// The champions of the board units, for the frames of one match. Entry `[f][i]` is the answer for
    /// unit `i` of frame `f`: nil if it is not certain. A frame takes part only if it has as many units
    /// as the snapshot has pieces (at least one, at most 12) and every piece has 1 to 3 stars.
    public static func names(_ frames: [SolverFrame]) -> [[UnitName?]] {
        var out: [[UnitName?]] = frames.map { [UnitName?](repeating: nil, count: $0.units.count) }
        let taking = frames.indices.filter { f in
            let n = frames[f].units.count
            return n > 0 && n == frames[f].board.count && n <= NameSolver.maxUnits
                && frames[f].board.allSatisfy { (1...3).contains($0.starLevel) }
        }
        guard !taking.isEmpty else { return out }
        let solved = NameSolver(frames: taking.map { frames[$0] }).solve()
        for (k, f) in taking.enumerated() { out[f] = solved[k] }
        return out
    }

    // MARK: Output

    /// Text of one cell, at most 8 characters: the name, and the star when it is 2 or 3.
    private static func label(_ row: PlacementRow) -> String {
        guard let name = row.name else { return "?" }
        let shown = displayName(name)
        guard let star = row.star, star == 2 || star == 3 else { return String(shown.prefix(8)) }
        let tail = "★\(star)"
        return String(shown.prefix(8 - tail.count)) + tail
    }

    /// The lines that `show` prints for one round. Empty input gives no lines.
    public static func describe(_ rows: [PlacementRow]) -> [String] {
        guard !rows.isEmpty else { return [] }
        let named = rows.contains { $0.name != nil }
        var board = [[String]](repeating: [String](repeating: ".", count: 7), count: 4)
        var bench = [Bool](repeating: false, count: 9)
        for r in rows {
            switch r.area {
            case .board where (1...4).contains(r.row) && (1...7).contains(r.col):
                board[r.row - 1][r.col - 1] = named ? label(r) : "●"
            case .bench where (1...9).contains(r.col):
                bench[r.col - 1] = true
            default: break
            }
        }
        // Without any name the cells only show that a unit stands there.
        var lines = [named ? "배치 (위가 앞줄, ?: 이름 모름):" : "배치 (위가 앞줄, ●: 유닛):"]
        for (i, cells) in board.enumerated() {
            // The game shifts rows 2 and 4 by half a cell.
            let indent = String(repeating: " ", count: i % 2 == 0 ? 3 : 7)
            let text = cells.map { $0.padding(toLength: 9, withPad: " ", startingAt: 0) }.joined()
            lines.append(indent + text.replacingOccurrences(of: " +$", with: "", options: .regularExpression))
        }
        lines.append("대기석: " + bench.map { $0 ? "■" : "□" }.joined(separator: " "))
        return lines
    }
}

// MARK: - Name solver

/// A small generator with a fixed seed, so that a match gives the same result at each run.
struct SeededGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }

    /// A number in 0..<n.
    mutating func below(_ n: Int) -> Int { Int((next() >> 33) % UInt64(max(1, n))) }

    /// A number in 0..<1.
    mutating func unit() -> Double { Double(next() >> 11) / Double(UInt64(1) << 53) }
}

/// Matches the units of the screenshots of one match with the pieces of the snapshots. Each champion has
/// one bar height (the same in every frame, after the scale of its row, its stars and its items), and
/// one look. The heights are not known: they are searched, starting from several guesses, and the guess
/// with the lowest total cost wins.
struct NameSolver {
    /// More units than this make the assignment search too big.
    static let maxUnits = 12
    /// A name is stored only if the bar height is within this many pixels of the height of its champion.
    static let tolerance = 3.5
    /// A name is stored only if the best answer with another champion costs this much more.
    static let minimumMargin = 5.0
    /// A name is stored only if its champion fits, and wins by the margin, in this many different frames of the match.
    static let minimumFrames = 3
    static let starts = 40
    /// Share of the look distance in the cost.
    static let appearanceWeight = 0.25

    /// Height scale of the board rows 1...4.
    private static let rowScale = [1.0, 1.032, 1.068, 1.109]
    /// Height scale of 1 to 3 stars.
    private static let starScale = [1.0, 1.0965, 1.2]
    /// Height that the item row adds.
    private static let itemOffset = 30.0
    /// Weight of each of the 8 columns of the look.
    private static let columnWeight = [0.3, 0.6, 1, 1.4, 1.4, 1, 0.6, 0.3]

    struct Unit {
        let raw: Double
        let rowScale: Double
        let star: Int
        let spread: [Int]
        /// Index in `thumbs`.
        let id: Int
    }

    struct Piece {
        let name: Int
        let star: Int
        let items: Int
    }

    struct Frame {
        let units: [Unit]
        let pieces: [Piece]
    }

    /// The result of one pass over all frames.
    struct Pass {
        /// `cost[f][i][j]` is the cost of the unit `i` of the frame `f` for the piece `j`.
        var cost: [[[Double]]]
        var columns: [[Int]]
        var total: Double
    }

    private let frames: [Frame]
    private let names: [String]
    private let pieceStars: [[Int]]
    private let distance: [Double]
    private let unitCount: Int

    init(frames source: [SolverFrame]) {
        let sortedNames = Array(Set(source.flatMap { $0.board.map(\.championName) })).sorted()
        names = sortedNames
        let index = Dictionary(uniqueKeysWithValues: sortedNames.enumerated().map { ($1, $0) })
        var thumbs: [[Int]] = []
        frames = source.map { f in
            Frame(
                units: f.units.map { u in
                    thumbs.append(u.thumb)
                    return Unit(
                        raw: Double(u.height),
                        rowScale: NameSolver.rowScale[min(max(u.row, 1), 4) - 1],
                        star: u.star, spread: u.itemSpread, id: thumbs.count - 1)
                },
                pieces: f.board.map { Piece(name: index[$0.championName]!, star: $0.starLevel, items: $0.itemNames.count) })
        }
        pieceStars = source.map { $0.board.map(\.starLevel) }
        // The look distance of every pair of units, once.
        unitCount = thumbs.count
        var d = [Double](repeating: 0, count: unitCount * unitCount)
        for a in 0..<unitCount {
            for b in (a + 1)..<max(a + 1, unitCount) {
                let value = NameSolver.lookDistance(thumbs[a], thumbs[b])
                d[a * unitCount + b] = value
                d[b * unitCount + a] = value
            }
        }
        distance = d
    }

    // MARK: Costs

    /// Weighted mean difference of two looks (240 values: 10 rows of 8 columns of RGB).
    static func lookDistance(_ a: [Int], _ b: [Int]) -> Double {
        var sum = 0.0, weight = 0.0
        for i in 0..<min(240, a.count, b.count) {
            let k = columnWeight[(i / 3) % 8]
            sum += k * Double(abs(a[i] - b[i]))
            weight += k
        }
        return weight == 0 ? 0 : sum / weight
    }

    /// The bar height of a unit as if it stood in row 1 with one star and no items, for a piece.
    private func height(_ u: Unit, _ p: Piece) -> Double {
        (u.raw - (p.items > 0 ? NameSolver.itemOffset : 0)) / u.rowScale / NameSolver.starScale[p.star - 1]
    }

    /// The cost of the stars and the item boxes of a unit for a piece.
    private func base(_ u: Unit, _ p: Piece) -> Double {
        var cost = u.star == p.star ? 0.0 : 5.0
        for k in 0..<3 {
            let bright = (k < u.spread.count ? u.spread[k] : 0) >= 36
            if (k < p.items) != bright { cost += k < p.items ? 2.5 : 1.2 }
        }
        return cost
    }

    /// The cheapest way to give each unit (row) its own piece (column), and its cost. Ties go to the
    /// answer that was found first.
    static func assignment(_ cost: [[Double]]) -> (cost: Double, columns: [Int]) {
        let n = cost.count
        var position = [Int](repeating: -1, count: 1 << n)
        var masks = [0]
        var costs = [0.0]
        var fromLayers: [[Int]] = []
        var pickLayers: [[Int]] = []
        for i in 0..<n {
            var nextMasks: [Int] = [], nextCosts: [Double] = [], from: [Int] = [], pick: [Int] = []
            for (s, mask) in masks.enumerated() {
                for j in 0..<n where mask >> j & 1 == 0 {
                    let k = mask | 1 << j
                    let value = costs[s] + cost[i][j]
                    let p = position[k]
                    if p < 0 {
                        position[k] = nextMasks.count
                        nextMasks.append(k)
                        nextCosts.append(value)
                        from.append(s)
                        pick.append(j)
                    } else if value < nextCosts[p] {
                        nextCosts[p] = value
                        from[p] = s
                        pick[p] = j
                    }
                }
            }
            for k in nextMasks { position[k] = -1 }
            masks = nextMasks
            costs = nextCosts
            fromLayers.append(from)
            pickLayers.append(pick)
        }
        var columns = [Int](repeating: 0, count: n)
        var s = 0
        for i in stride(from: n - 1, through: 0, by: -1) {
            columns[i] = pickLayers[i][s]
            s = fromLayers[i][s]
        }
        return (costs[0], columns)
    }

    // MARK: Search

    /// Starting guesses: for each champion the height that most of its frames show and the other frames do not.
    private func firstHeights() -> [Double] {
        var heights = [Double](repeating: 110, count: names.count)
        let withName = names.indices.map { n in frames.indices.filter { frames[$0].pieces.contains { $0.name == n } } }
        for n in names.indices {
            let own = withName[n]
            var candidates = Set<Int>()
            for f in own {
                for p in frames[f].pieces where p.name == n {
                    for u in frames[f].units { candidates.insert(Int(height(u, p).rounded(.toNearestOrEven))) }
                }
            }
            if candidates.isEmpty { candidates = [110] }
            let others = frames.indices.filter { !own.contains($0) }
            func score(_ h: Double) -> Double {
                var hit = 0.0, total = 0.0
                for f in own {
                    for p in frames[f].pieces where p.name == n {
                        total += 1
                        if frames[f].units.contains(where: { abs(height($0, p) - h) <= 2.5 }) { hit += 1 }
                    }
                }
                var seen = 0.0
                for f in others {
                    let probe = frames[f].units.contains { u in
                        (0...1).contains { k in
                            abs(height(u, Piece(name: 0, star: max(u.star, 1), items: k)) - h) <= 2.5
                        }
                    }
                    if probe { seen += 1 }
                }
                return hit / total - 0.7 * seen / Double(max(1, others.count))
            }
            var best = candidates.sorted()[0]
            var bestScore = score(Double(best))
            for c in candidates.sorted().dropFirst() {
                let s = score(Double(c))
                if s > bestScore { best = c; bestScore = s }
            }
            heights[n] = Double(best)
        }
        return heights
    }

    /// The value that most of the others are within 2 of, averaged with those. The first of equals wins.
    private static func mode(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        var best = values[0]
        var bestKey = (-1, 0.0)
        for x in values {
            let key = (values.filter { abs(x - $0) <= 2 }.count, -abs(x))
            if key.0 > bestKey.0 || (key.0 == bestKey.0 && key.1 > bestKey.1) {
                best = x
                bestKey = key
            }
        }
        let near = values.filter { abs(best - $0) <= 2 }
        return near.reduce(0, +) / Double(near.count)
    }

    /// Passes over all frames until the answer stops changing (at most 12), from the heights `start`.
    private func search(from start: [Double]) -> (pass: Pass, heights: [Double]) {
        var heights = start
        // Units of the previous pass that were given to each champion: (frame, unit id).
        var looks = [[(frame: Int, id: Int)]](repeating: [], count: names.count)
        var last: [[Int]]?
        var pass = Pass(cost: [], columns: [], total: 0)
        for _ in 0..<12 {
            var costs: [[[Double]]] = [], columns: [[Int]] = []
            var total = 0.0
            for (f, frame) in frames.enumerated() {
                var matrix: [[Double]] = []
                for u in frame.units {
                    var row: [Double] = []
                    for p in frame.pieces {
                        let d = abs(height(u, p) - heights[p.name])
                        var c = base(u, p) + (d <= NameSolver.tolerance ? 0 : min(16, 5 + d * 0.5))
                        var nearest: Double?
                        for other in looks[p.name] where other.frame != f {
                            let v = distance[u.id * unitCount + other.id]
                            if nearest == nil || v < nearest! { nearest = v }
                        }
                        if let nearest { c += min(10, nearest * NameSolver.appearanceWeight) }
                        row.append(c)
                    }
                    matrix.append(row)
                }
                let best = NameSolver.assignment(matrix)
                costs.append(matrix)
                columns.append(best.columns)
                for (i, j) in best.columns.enumerated() { total += matrix[i][j] }
            }
            pass = Pass(cost: costs, columns: columns, total: total)
            var seen = [[Double]](repeating: [], count: names.count)
            looks = [[(frame: Int, id: Int)]](repeating: [], count: names.count)
            for (f, frame) in frames.enumerated() {
                for (i, j) in columns[f].enumerated() {
                    let p = frame.pieces[j]
                    seen[p.name].append(height(frame.units[i], p))
                    looks[p.name].append((f, frame.units[i].id))
                }
            }
            heights = names.indices.map { NameSolver.mode(seen[$0]) ?? heights[$0] }
            if let last, last == columns { break }
            last = columns
        }
        return (pass, heights)
    }

    /// The best of `starts` searches. Later starts move a few heights of the best one so far.
    func solve() -> [[UnitName?]] {
        let first = firstHeights()
        var generator = SeededGenerator(seed: 1)
        var best: (pass: Pass, heights: [Double])?
        for k in 0..<NameSolver.starts {
            var heights = best?.heights ?? first
            if k > 0 {
                let count = min(names.count, [2, 3, 4, 6][generator.below(4)])
                var pool = names.indices.map { $0 }
                for _ in 0..<count {
                    let n = pool.remove(at: generator.below(pool.count))
                    var guesses: [Double] = []
                    for frame in frames where frame.pieces.contains(where: { $0.name == n }) {
                        for u in frame.units {
                            let items = generator.unit() < 0.5 ? 1 : 0
                            guesses.append(height(u, Piece(name: n, star: max(u.star, 1), items: items)))
                        }
                    }
                    heights[n] = guesses[generator.below(guesses.count)]
                }
            }
            let result = search(from: heights)
            if best == nil || result.pass.total < best!.pass.total { best = result }
        }
        guard let (pass, heights) = best else { return [] }
        // A champion that fits and wins by the margin in only one or two frames got its height from those
        // frames: no name.
        var fitting = [Set<Int>](repeating: [], count: names.count)
        for (f, frame) in frames.enumerated() {
            for (i, j) in pass.columns[f].enumerated() {
                let piece = frame.pieces[j]
                if abs(height(frame.units[i], piece) - heights[piece.name]) <= NameSolver.tolerance,
                   margin(pass.cost[f], pass.columns[f], unit: i, frame: frame) >= NameSolver.minimumMargin {
                    fitting[piece.name].insert(f)
                }
            }
        }
        return frames.indices.map { f in
            let frame = frames[f]
            return frame.units.indices.map { i -> UnitName? in
                let j = pass.columns[f][i]
                let piece = frame.pieces[j]
                guard abs(height(frame.units[i], piece) - heights[piece.name]) <= NameSolver.tolerance,
                      fitting[piece.name].count >= NameSolver.minimumFrames,
                      margin(pass.cost[f], pass.columns[f], unit: i, frame: frame) >= NameSolver.minimumMargin
                else { return nil }
                return UnitName(name: names[piece.name], star: pieceStars[f][j])
            }
        }
    }

    /// How much more the best answer costs if the unit has another champion.
    private func margin(_ cost: [[Double]], _ columns: [Int], unit i: Int, frame: Frame) -> Double {
        var changed = cost
        let name = frame.pieces[columns[i]].name
        for (j, p) in frame.pieces.enumerated() where p.name == name { changed[i][j] = 999 }
        return NameSolver.assignment(changed).cost - NameSolver.assignment(cost).cost
    }
}

// MARK: - Reading

/// Finds the health bars of the own units in a screenshot of the planning phase.
enum BoardReader {
    /// Own full units have a bar of this width. Other bars (copies, monsters) have another one.
    static let barWidths = 80...86

    static func read(frameAt url: URL) throws -> [UnitBar]? {
        guard let image = ImageTools.load(url) else { throw FrameReadError("화면을 열 수 없습니다") }
        // The cells are measured at the reference size only.
        guard HUDLayout.fit(width: image.width, height: image.height) == .verified else { return nil }
        // Another player's board shows other units and hides the own bar. No level text: no board.
        guard let levelCrop = ImageTools.crop(image, HUDLayout.level),
              try HUDReader.text(levelCrop, languages: ["ko-KR", "en-US"]).text.contains("레벨")
        else { return nil }
        return bars(in: image)
    }

    /// The pixels of an image as red, green, blue, alpha bytes.
    private struct Pixels {
        let context: CGContext
        let bytes: UnsafeMutablePointer<UInt8>
        let width: Int
        let height: Int

        init?(_ image: CGImage) {
            let c = ImageTools.canvas(image.width, image.height)
            c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let data = c.data else { return nil }
            context = c
            bytes = data.assumingMemoryBound(to: UInt8.self)
            width = image.width
            height = image.height
        }

        func at(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let i = y * context.bytesPerRow + x * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
        }

        func isGreen(_ x: Int, _ y: Int) -> Bool {
            let p = at(x, y)
            return p.g > 110 && p.g - p.r > 45 && p.g - p.b > 45
        }
    }

    /// Full green bars: runs of 40 or more green pixels (gaps up to 3) in the same place on neighbouring
    /// lines, 3 to 12 lines high and of the width of an own unit.
    static func bars(in image: CGImage) -> [UnitBar]? {
        guard let px = Pixels(image) else { return nil }
        var runs: [(y: Int, a: Int, b: Int)] = []
        for y in 300..<1210 {
            var x = 380
            while x < 2060 {
                guard px.isGreen(x, y) else {
                    x += 1
                    continue
                }
                var end = x, k = x + 1, gap = 0
                while k < 2100, gap <= 3 {
                    if px.isGreen(k, y) {
                        end = k
                        gap = 0
                    } else {
                        gap += 1
                    }
                    k += 1
                }
                if end - x + 1 >= 40 { runs.append((y, x, end)) }
                x = end + 1
            }
        }
        var found: [(x0: Int, x1: Int, y0: Int, y1: Int)] = []
        for run in runs {
            if let i = found.lastIndex(where: { $0.y1 >= run.y - 1 && abs($0.x0 - run.a) <= 4 && abs($0.x1 - run.b) <= 4 }) {
                found[i].y1 = run.y
            } else {
                found.append((run.a, run.b, run.y, run.y))
            }
        }
        return found
            .filter { (3...12).contains($0.y1 - $0.y0 + 1) && barWidths.contains($0.x1 - $0.x0 + 1) }
            .map { describe($0, px) }
    }

    /// The badge, the item boxes and the body picture of a bar.
    private static func describe(_ b: (x0: Int, x1: Int, y0: Int, y1: Int), _ px: Pixels) -> UnitBar {
        // Badge left of the bar: silver and warm pixels, and the mean green share of the warm ones.
        var silver = 0, warm = 0, greenShare = 0
        for y in (b.y0 - 9)...(b.y1 + 9) {
            for x in max(0, b.x0 - 28)..<(b.x0 - 2) {
                let p = px.at(x, y)
                if min(p.r, p.g, p.b) >= 120, p.b >= p.r, p.b - p.r <= 70 {
                    silver += 1
                } else if p.r > 130, p.r > p.g, p.g > p.b, p.r - p.b >= 40 {
                    warm += 1
                    greenShare += p.g * 100 / p.r
                }
            }
        }
        // Brightness spread of three boxes of 30 px under the bar, one per item place.
        var spread: [Int] = []
        for k in 0..<3 {
            var n = 0, sum = 0, squares = 0
            let left = b.x0 - 14 + k * 35
            for y in (b.y1 + 10)..<(b.y1 + 38) {
                for x in left..<(left + 30) {
                    let p = px.at(x, y)
                    let v = (p.r + p.g + p.b) / 3
                    n += 1
                    sum += v
                    squares += v * v
                }
            }
            spread.append(Int(Double(squares / n - (sum / n) * (sum / n)).squareRoot()))
        }
        // Body: 10 rows of 8 cells of 12x8 pixels under the bar and its items.
        var thumb: [Int] = []
        let middle = (b.x0 + b.x1) / 2 - 8
        for r in 0..<10 {
            for q in 0..<8 {
                var sums = (0, 0, 0), n = 0
                let left = middle - 48 + q * 12, top = b.y1 + 42 + r * 8
                for y in top..<(top + 8) {
                    for x in left..<(left + 12) where x >= 0 && x < px.width && y < px.height {
                        let p = px.at(x, y)
                        sums.0 += p.r
                        sums.1 += p.g
                        sums.2 += p.b
                        n += 1
                    }
                }
                n = max(1, n)
                thumb += [sums.0 / n, sums.1 / n, sums.2 / n]
            }
        }
        return UnitBar(
            x0: b.x0, x1: b.x1, y0: b.y0, y1: b.y1, silver: silver, warm: warm,
            warmGreenRatio: warm > 0 ? greenShare / warm : 0, itemSpread: spread, thumb: thumb)
    }
}
