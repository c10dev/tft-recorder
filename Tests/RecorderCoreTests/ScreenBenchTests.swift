import Foundation
import XCTest
@testable import RecorderCore

/// Scores the product reader on real screenshots. Needs `TFT_BENCH_DIR` (the probe folder with
/// `match/`, `sampleN.txt` and `truthN.txt`). Without it every test is skipped.
final class ScreenBenchTests: XCTestCase {
    private func benchDir() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["TFT_BENCH_DIR"], !path.isEmpty else {
            throw XCTSkip("TFT_BENCH_DIR is not set")
        }
        return URL(fileURLWithPath: path)
    }

    private func lines(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init)
    }

    private struct Tally {
        var correct = 0, wrong = 0, unread = 0, falseReading = 0, visible = 0
        var details: [String] = []
    }

    private func score(_ truth: String, _ got: String?, _ tally: inout Tally, _ label: String) {
        if truth == "?" { return }
        if truth == "-" {
            if let got { tally.falseReading += 1; tally.details.append("\(label): not visible but read \(got)") }
            return
        }
        tally.visible += 1
        if got == truth {
            tally.correct += 1
        } else if got == nil {
            tally.unread += 1
        } else {
            tally.wrong += 1
            tally.details.append("\(label): truth \(truth) read \(got!)")
        }
    }

    /// `sample2.txt` and `truth2.txt` of the bench folder. Sample 1 (`sample.txt`, `truth1.txt`) too if it is there.
    private func runHUD(sampleFile: String, truthFile: String) throws {
        let dir = try benchDir()
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(sampleFile).path) else {
            throw XCTSkip("no \(sampleFile)")
        }
        let files = try lines(dir.appendingPathComponent(sampleFile))
        let truth = try lines(dir.appendingPathComponent(truthFile)).map { $0.split(separator: " ").map(String.init) }
        XCTAssertEqual(files.count, truth.count)
        let reader = HUDReader()
        var stage = Tally(), level = Tally(), xp = Tally(), gold = Tally()
        let started = Date()
        let reads = try (0..<files.count).map { i in
            try reader.read(frameAt: dir.appendingPathComponent("match").appendingPathComponent(files[i]))
        }
        let seconds = Date().timeIntervalSince(started)
        for (i, read) in reads.enumerated() {
            let t = truth[i]
            let r = read.reading
            score(t[1], r.stage, &stage, "stage \(t[0])")
            score(t[2], r.level.map(String.init), &level, "level \(t[0])")
            score(t[3], r.xp, &xp, "xp \(t[0])")
            score(t[4], r.gold.map(String.init), &gold, "gold \(t[0])")
        }
        print(String(format: "%@: %d frames in %.1f s (%.2f s per frame)", sampleFile, files.count, seconds, seconds / Double(files.count)))
        // Rates, not counts: the number of screenshots differs between samples.
        let minimum = ["stage": 0.98, "level": 0.98, "xp": 0.98, "gold": 0.95]
        for (name, t) in [("stage", stage), ("level", level), ("xp", xp), ("gold", gold)] {
            let rate = t.visible == 0 ? 1.0 : Double(t.correct) / Double(t.visible)
            print("  \(name): visible \(t.visible) correct \(t.correct) wrong \(t.wrong) unread \(t.unread) false \(t.falseReading) rate \(rate) \(t.details.prefix(6))")
            XCTAssertEqual(t.wrong, 0, "\(name) wrong values")
            XCTAssertEqual(t.falseReading, 0, "\(name) read from a screen that does not show it")
            XCTAssertGreaterThanOrEqual(rate, minimum[name]!, name)
        }
    }

    func testSample1Hud() throws {
        try runHUD(sampleFile: "sample.txt", truthFile: "truth1.txt")
    }

    func testSample2Hud() throws {
        try runHUD(sampleFile: "sample2.txt", truthFile: "truth2.txt")
    }

    private func trimSymbols(_ s: String) -> String {
        var t = Substring(s)
        while let last = t.last, !(last.isLetter || last.isNumber) { t = t.dropLast() }
        return String(t)
    }

    func testSample3Shop() throws {
        let dir = try benchDir()
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("sample3.txt").path) else {
            throw XCTSkip("no sample3.txt")
        }
        let files = try lines(dir.appendingPathComponent("sample3.txt"))
        let truth = try String(contentsOf: dir.appendingPathComponent("truth3.txt"), encoding: .utf8)
            .components(separatedBy: "\n").filter { !$0.isEmpty }.map { $0.components(separatedBy: ",") }
        XCTAssertEqual(files.count, truth.count)
        let reader = HUDReader()
        var correct = 0, wrong = 0, unread = 0, emptied = 0, total = 0
        var bad: [String] = []
        for (i, file) in files.enumerated() {
            let read = try reader.read(frameAt: dir.appendingPathComponent("match").appendingPathComponent(file))
            let slots = read.reading.shop
            for slot in 0..<5 {
                let want = truth[i][slot]
                var got = ""
                var empty = true
                if let slots {
                    switch slots[slot] {
                    case .name(let n): got = n; empty = false
                    case .empty: break
                    case .unread: empty = false
                    }
                }
                if want.isEmpty {
                    if !got.isEmpty { wrong += 1; bad.append("\(file) \(slot): truth empty, read \(got)") }
                    continue
                }
                total += 1
                if trimSymbols(got) == trimSymbols(want) {
                    correct += 1
                } else if got.isEmpty {
                    if empty { emptied += 1 } else { unread += 1 }
                    bad.append("\(file) \(slot): truth \(want), read nothing (\(empty ? "empty" : "unread"))")
                } else {
                    wrong += 1
                    bad.append("\(file) \(slot): truth \(want), read \(got)")
                }
            }
        }
        print("shop: names \(total) correct \(correct) wrong \(wrong) unread \(unread) taken as empty \(emptied) \(bad.prefix(8))")
        XCTAssertGreaterThan(total, 0)
        XCTAssertGreaterThanOrEqual(Double(correct) / Double(total), 0.99)
        XCTAssertEqual(wrong, 0)
        XCTAssertEqual(emptied, 0)
    }

    /// Screenshots with a sale panel over the shop: the shop is not visible, so it is nil.
    /// `TFT_BENCH_SALE_LIST` names a file with the epoch ms of such screenshots, one per line.
    func testSalePanelHidesTheShop() throws {
        let dir = try benchDir()
        guard let list = ProcessInfo.processInfo.environment["TFT_BENCH_SALE_LIST"] else {
            throw XCTSkip("TFT_BENCH_SALE_LIST is not set")
        }
        let reader = HUDReader()
        var visible: [String] = []
        let names = try lines(URL(fileURLWithPath: list))
        for t in names {
            let read = try reader.read(frameAt: dir.appendingPathComponent("match/\(t).heic"))
            if read.reading.shop != nil { visible.append(t) }
        }
        print("sale panel frames: \(names.count), shop shown as visible: \(visible)")
        XCTAssertEqual(visible, [])
    }

    /// A real screenshot where every slot is empty or unread and a panel covers the shop.
    func testShopWithoutNamesUnderAPanelIsHidden() throws {
        let dir = try benchDir()
        let url = dir.appendingPathComponent("match/1796704335400.heic")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("no such screenshot") }
        XCTAssertNil(try HUDReader().read(frameAt: url).reading.shop)
    }

    // MARK: Augments

    /// Copies the screenshots of the three augment preparations and the real database, then runs
    /// the analyzer. `TFT_BENCH_DB` may name the folder with `recorder.sqlite`; the default is
    /// `dbAtev` next to the bench folder.
    func testAugmentOffersAndPicks() throws {
        let dir = try benchDir()
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.appendingPathComponent("aug4.txt").path) else { throw XCTSkip("no aug4.txt") }
        let dbDir = ProcessInfo.processInfo.environment["TFT_BENCH_DB"].map { URL(fileURLWithPath: $0) }
            ?? dir.deletingLastPathComponent().appendingPathComponent("dbAtev")
        guard fm.fileExists(atPath: dbDir.appendingPathComponent("recorder.sqlite").path) else {
            throw XCTSkip("no recorder.sqlite next to the bench folder")
        }
        let tmp = fm.temporaryDirectory.appendingPathComponent("tftrec-bench-" + UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        for name in ["recorder.sqlite", "recorder.sqlite-wal", "recorder.sqlite-shm"] {
            let src = dbDir.appendingPathComponent(name)
            if fm.fileExists(atPath: src.path) { try fm.copyItem(at: src, to: tmp.appendingPathComponent(name)) }
        }
        let matchId = try XCTUnwrap(lines(dir.appendingPathComponent("match_id.txt")).first)
        let frames = tmp.appendingPathComponent("frames/\(matchId)")
        try fm.createDirectory(at: frames, withIntermediateDirectories: true)
        for list in ["aug4", "aug12", "aug19"] {
            for name in try lines(dir.appendingPathComponent("\(list).txt")) {
                try fm.copyItem(
                    at: dir.appendingPathComponent("match").appendingPathComponent(name),
                    to: frames.appendingPathComponent(name))
            }
        }
        let store = try Store(dataDir: tmp)
        let analyzer = ScreenAnalyzer(store: store, reader: HUDReader(), options: AnalyzerOptions(keepFrames: true))
        let started = Date()
        let outcome = analyzer.analyze(matchId: matchId)
        print("augment windows: \(Date().timeIntervalSince(started)) s")
        guard case .analyzed = outcome else { return XCTFail("\(outcome)") }

        var sets: [Int: [[String]]] = [:]
        let rows = try store.offers(matchId: matchId)
        for at in Set(rows.map { "\($0.pickNo):\($0.at)" }).sorted(by: {
            let a = $0.split(separator: ":").map { Int64($0)! }, b = $1.split(separator: ":").map { Int64($0)! }
            return (a[0], a[1]) < (b[0], b[1])
        }) {
            let parts = at.split(separator: ":").map { Int64($0)! }
            let names = (1...3).map { s in rows.first { Int64($0.pickNo) == parts[0] && $0.at == parts[1] && $0.slot == s }?.name ?? "?" }
            sets[Int(parts[0]), default: []].append(names)
        }
        for p in 1...3 { print("pick \(p): \(sets[p] ?? [])") }
        let picks = try store.picks(matchId: matchId)
        print("picks: \(picks)")
        XCTAssertEqual(sets[1]?.first, ["출정", "사신", "복제"])
        XCTAssertEqual(sets[1]?.last, ["후방 설계도", "강철의 심장", "복제"])
        XCTAssertEqual(sets[2]?.first, ["고단수", "화력 집중", "유리 대포"])
        XCTAssertEqual(sets[2]?.last, ["전기 충전", "화력 집중", "유리 대포"])
        XCTAssertEqual(sets[3]?.first, ["유리 대포 II", "위대한 솔로", "지크의 전령"])
        XCTAssertEqual(sets[3]?.last, ["지팡이 제작자 II", "U.R.F", "아케인 빅토르이!"])
        XCTAssertTrue(sets[3]?.contains { $0.contains("U.R.F") } ?? false)
        XCTAssertEqual(picks.first { $0.pickNo == 1 }?.name, "복제")
        XCTAssertEqual(picks.first { $0.pickNo == 1 }?.source, "auto")
        XCTAssertEqual(picks.first { $0.pickNo == 3 }?.name, "U.R.F")
        XCTAssertEqual(picks.first { $0.pickNo == 3 }?.source, "auto")
        XCTAssertEqual(picks.first { $0.pickNo == 2 }?.source, "unknown")
    }
}
