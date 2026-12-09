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
        print("shop: names \(total) correct \(correct) wrong \(wrong) unread \(unread) taken as empty \(emptied) \(bad)")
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

    // MARK: Hand-checked truth files

    /// `gold_truth.txt`: `<ms> <value>` per line. `-` means no gold on the screen, `?59` means nil or 59.
    func testGoldTruth() throws {
        let dir = try benchDir()
        let file = dir.appendingPathComponent("gold_truth.txt")
        guard FileManager.default.fileExists(atPath: file.path) else { throw XCTSkip("no gold_truth.txt") }
        let reader = HUDReader()
        var total = 0, wrong: [String] = [], unread = 0
        for line in try lines(file) {
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count == 2 else { continue }
            let read = try reader.read(frameAt: dir.appendingPathComponent("match/\(parts[0]).heic"))
            let got = read.reading.gold
            total += 1
            switch parts[1] {
            case "-":
                if let got { wrong.append("\(parts[0]): truth none, read \(got)") }
            case let t where t.hasPrefix("?"):
                if let got, String(got) != String(t.dropFirst()) { wrong.append("\(parts[0]): truth nil or \(t.dropFirst()), read \(got)") }
            case let t:
                if let got {
                    if String(got) != t { wrong.append("\(parts[0]): truth \(t), read \(got)") }
                } else {
                    unread += 1
                }
            }
        }
        print("gold: lines \(total) wrong \(wrong.count) unread \(unread)")
        for w in wrong { print("  \(w)") }
        XCTAssertGreaterThan(total, 0)
        XCTAssertEqual(wrong, [])
        XCTAssertLessThanOrEqual(Double(unread) / Double(max(total, 1)), 0.02)
    }

    /// `shop_truth.txt`: `<ms> <slot> <name>` per line. The name may have spaces.
    func testShortShopNames() throws {
        let dir = try benchDir()
        let file = dir.appendingPathComponent("shop_truth.txt")
        guard FileManager.default.fileExists(atPath: file.path) else { throw XCTSkip("no shop_truth.txt") }
        let reader = HUDReader()
        var total = 0, unread = 0
        var wrong: [String] = []
        for line in try lines(file) {
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count == 3, let slot = Int(parts[1]), (0..<5).contains(slot) else { continue }
            let read = try reader.read(frameAt: dir.appendingPathComponent("match/\(parts[0]).heic"))
            total += 1
            if case .name(let n)? = read.reading.shop?[slot] {
                if n != parts[2] { wrong.append("\(parts[0]) \(slot): truth \(parts[2]), read \(n)") }
            } else {
                unread += 1
            }
        }
        print("short shop names: lines \(total) wrong \(wrong.count) unread \(unread)")
        for w in wrong { print("  \(w)") }
        XCTAssertGreaterThan(total, 0)
        XCTAssertEqual(wrong, [])
        XCTAssertLessThanOrEqual(Double(unread) / Double(max(total, 1)), 0.10)
    }

    // MARK: Augments

    /// Copies the screenshots of the three augment preparations and the real database into a
    /// temporary folder, then runs the analyzer. `TFT_BENCH_DB` may name the folder with
    /// `recorder.sqlite`; the default is `dbAtev` next to the bench folder (`db` in it for a truth file). `dropPicks` deletes the
    /// pick rows of the copy first, so that a hand-set (`manual`) pick does not hide the `auto` one.
    private func analyzeAugments(
        dir: URL, dbDir: URL, dropPicks: Bool
    ) throws -> (offers: [Int: [[String]]], picks: [PickRow]) {
        let fm = FileManager.default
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
        if dropPicks { try store.run("DELETE FROM augment_pick WHERE match_id = ?1", [.text(matchId)]) }
        // A copy of a cleaned match has an old analysis row that refuses a new read.
        try store.run("DELETE FROM screen_analysis WHERE match_id = ?1", [.text(matchId)])
        let analyzer = ScreenAnalyzer(store: store, reader: HUDReader(), options: AnalyzerOptions(keepFrames: true))
        let started = Date()
        let outcome = analyzer.analyze(matchId: matchId)
        print("augment windows: \(Date().timeIntervalSince(started)) s")
        guard case .analyzed = outcome else {
            XCTFail("\(outcome)")
            return ([:], [])
        }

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
        return (sets, picks)
    }

    private func augmentDB(_ dir: URL, fallback: URL) throws -> URL {
        let dbDir = ProcessInfo.processInfo.environment["TFT_BENCH_DB"].map { URL(fileURLWithPath: $0) } ?? fallback
        guard FileManager.default.fileExists(atPath: dbDir.appendingPathComponent("recorder.sqlite").path) else {
            throw XCTSkip("no recorder.sqlite next to the bench folder")
        }
        return dbDir
    }

    /// The expectations of the first match (`probe`). A folder with `augment_truth.txt` is tested by
    /// `testAugmentTruthFile` instead.
    func testAugmentOffersAndPicks() throws {
        let dir = try benchDir()
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.appendingPathComponent("aug4.txt").path) else { throw XCTSkip("no aug4.txt") }
        guard !fm.fileExists(atPath: dir.appendingPathComponent("augment_truth.txt").path) else {
            throw XCTSkip("augment_truth.txt is there: see testAugmentTruthFile")
        }
        let (sets, picks) = try analyzeAugments(dir: dir, dbDir: try augmentDB(dir, fallback: dir.deletingLastPathComponent().appendingPathComponent("dbAtev")),
            dropPicks: false)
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

    /// `augment_truth.txt`: `offer <n> a/b/c` lines (all offers of pick n, in order) and `pick <n> <name>`.
    func testAugmentTruthFile() throws {
        let dir = try benchDir()
        let file = dir.appendingPathComponent("augment_truth.txt")
        guard FileManager.default.fileExists(atPath: file.path) else { throw XCTSkip("no augment_truth.txt") }
        var wantOffers: [Int: [[String]]] = [:]
        var wantPicks: [Int: String] = [:]
        for line in try lines(file) {
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count == 3, let n = Int(parts[1]) else { continue }
            if parts[0] == "offer" {
                wantOffers[n, default: []].append(parts[2].components(separatedBy: "/"))
            } else if parts[0] == "pick" {
                wantPicks[n] = parts[2]
            }
        }
        let (sets, picks) = try analyzeAugments(dir: dir, dbDir: try augmentDB(dir, fallback: dir.appendingPathComponent("db")),
            dropPicks: true)
        for n in wantOffers.keys.sorted() {
            XCTAssertEqual(sets[n] ?? [], wantOffers[n], "offers of pick \(n)")
        }
        for n in wantPicks.keys.sorted() {
            let pick = picks.first { $0.pickNo == n }
            XCTAssertEqual(pick?.name, wantPicks[n], "pick \(n)")
            XCTAssertEqual(pick?.source, "auto", "pick \(n)")
        }
    }

    /// `TFT_BENCH_TRAITS`: a folder with `frames/<epoch>.heic` and `truth.tsv`
    /// (`file<TAB>slot<TAB>tier<TAB>name<TAB>count`). Slot 0 only names a frame. Nine covered lines: no panel.
    func testTraits() throws {
        guard let path = ProcessInfo.processInfo.environment["TFT_BENCH_TRAITS"], !path.isEmpty else {
            throw XCTSkip("TFT_BENCH_TRAITS is not set")
        }
        let dir = URL(fileURLWithPath: path)
        var truth: [String: [Int: TraitRow]] = [:]
        var order: [String] = []
        for line in try lines(dir.appendingPathComponent("truth.tsv")) {
            let f = line.components(separatedBy: "\t")
            guard f.count >= 3, let slot = Int(f[1]) else { continue }
            if truth[f[0]] == nil { truth[f[0]] = [:]; order.append(f[0]) }
            if slot == 0 { continue }
            let name = f.count > 3 && !f[3].isEmpty ? f[3] : nil
            let count = f.count > 4 ? Int(f[4]) : nil
            truth[f[0]]?[slot] = TraitRow(slot: slot, tier: TraitTier(rawValue: f[2]) ?? .covered, name: name, count: count)
        }
        let reader = HUDReader()
        var frames = 0, rows = 0, wrong = 0, unread = 0
        var details: [String] = []
        let started = Date()
        for file in order {
            let want = (1...9).compactMap { truth[file]?[$0] }
            let hidden = want.count == 9 && want.allSatisfy { $0.tier == .covered }
            let got = try reader.traits(frameAt: dir.appendingPathComponent("frames").appendingPathComponent(file))
            frames += 1
            if hidden {
                if got != nil { wrong += 1; details.append("\(file): expected no panel") }
                continue
            }
            guard let got else { unread += want.count; details.append("\(file): no panel"); continue }
            for w in want {
                rows += 1
                guard let g = got.first(where: { $0.slot == w.slot }) else {
                    wrong += 1; details.append("\(file) \(w.slot): missing"); continue
                }
                if g == w { continue }
                if g.tier == w.tier, g.name == nil || g.count == nil { unread += 1; details.append("\(file) unread \(g) want \(w)") }
                else { wrong += 1; details.append("\(file) wrong \(g) want \(w)") }
            }
            for g in got where !want.contains(where: { $0.slot == g.slot }) {
                wrong += 1; details.append("\(file) \(g.slot): extra \(g)")
            }
        }
        print(String(format: "traits: frames %d lines %d wrong %d unread %d in %.1f s", frames, rows, wrong, unread, Date().timeIntervalSince(started)))
        for d in details.prefix(20) { print("  \(d)") }
        XCTAssertEqual(wrong, 0)
        XCTAssertLessThanOrEqual(Double(unread), Double(max(rows, 1)) * 0.01)
    }

    /// `TFT_BENCH_PLACEMENT`: a folder with `data/` (a database and `frames/`, real data) and `truth.tsv`
    /// (`match<TAB>at<TAB>area<TAB>row<TAB>col<TAB>name`). A `frame` line only lists a frame. An empty name
    /// means that no certain name was found. The data is copied to a temporary folder first.
    func testPlacement() throws {
        guard let path = ProcessInfo.processInfo.environment["TFT_BENCH_PLACEMENT"], !path.isEmpty else {
            throw XCTSkip("TFT_BENCH_PLACEMENT is not set")
        }
        let dir = URL(fileURLWithPath: path)
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("tftrec-bench-" + UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        let data = tmp.appendingPathComponent("data")
        try fm.copyItem(at: dir.appendingPathComponent("data"), to: data)

        struct Key: Hashable { var match: String; var at: Int64; var area: String; var row: Int; var col: Int }
        var truth: [Key: String] = [:]
        var truthFrames = 0
        for line in try lines(dir.appendingPathComponent("truth.tsv")) {
            let f = line.components(separatedBy: "\t")
            guard f.count >= 5, let at = Int64(f[1]) else { continue }
            if f[2] == "frame" { truthFrames += 1; continue }
            guard let row = Int(f[3]), let col = Int(f[4]) else { continue }
            truth[Key(match: f[0], at: at, area: f[2], row: row, col: col)] = f.count > 5 ? f[5] : ""
        }

        let store = try Store(dataDir: data)
        defer { store.closeDatabase() }
        let analyzer = ScreenAnalyzer(store: store, reader: HUDReader(), options: AnalyzerOptions(keepFrames: true))
        var got: [Key: String?] = [:]
        var frames = 0
        let started = Date()
        for id in try store.placementPending() {
            guard case .read(let n) = analyzer.readPlacement(matchId: id) else { XCTFail("match not read"); continue }
            frames += n
            for p in try store.placements(matchId: id) {
                got[Key(match: id, at: p.at, area: p.row.area.rawValue, row: p.row.row, col: p.row.col)] = p.row.name
            }
        }
        let seconds = Date().timeIntervalSince(started)

        let missing = truth.keys.filter { got[$0] == nil }
        let extra = got.keys.filter { truth[$0] == nil }
        if !BoardRules.storesNames {
            let named = got.values.filter { $0 != nil }.count
            print(String(
                format: "placement: frames %d (truth %d) cells %d (truth %d) missing %d extra %d, names are off: stored names %d, %.1f s",
                frames, truthFrames, got.count, truth.count, missing.count, extra.count, named, seconds))
            for key in missing.prefix(10) { print("  missing \(key.at) \(key.area) \(key.row),\(key.col)") }
            for key in extra.prefix(10) { print("  extra \(key.at) \(key.area) \(key.row),\(key.col)") }
            XCTAssertEqual(missing.count + extra.count, 0, "cells that differ from the truth")
            XCTAssertEqual(named, 0, "names are off")
            return
        }
        // The frames of each champion in the truth (only named cells show it).
        var truthFramesOf: [String: Set<Int64>] = [:]
        for (key, want) in truth where !want.isEmpty { truthFramesOf["\(key.match)/\(want)", default: []].insert(key.at) }
        var truthNames = 0, given = 0, differing = 0, extraNames = 0, unsure = 0
        var details: [String] = []
        for (key, want) in truth where !want.isEmpty {
            truthNames += 1
            guard let value = got[key], let name = value else { continue }
            if displayRaw(name) == want { given += 1 } else { differing += 1; details.append("\(key.at) \(key.row),\(key.col): \(name) want \(want)") }
        }
        for (key, value) in got where truth[key] == "" {
            guard let name = value else { continue }
            extraNames += 1
            if (truthFramesOf["\(key.match)/\(displayRaw(name))"]?.count ?? 0) < 3 {
                unsure += 1
                details.append("\(key.at) \(key.row),\(key.col): \(name) given for a champion in fewer than 3 frames")
            }
        }
        let share = truthNames == 0 ? 1 : Double(given) / Double(truthNames)
        print(String(
            format: "placement: frames %d (truth %d) cells %d (truth %d) missing %d extra %d, names given %d of %d (%.1f%%) differing %d, names where truth has none %d (of a rare champion %d), %.1f s",
            frames, truthFrames, got.count, truth.count, missing.count, extra.count, given, truthNames, share * 100,
            differing, extraNames, unsure, seconds))
        for key in missing.prefix(10) { print("  missing \(key.at) \(key.area) \(key.row),\(key.col)") }
        for key in extra.prefix(10) { print("  extra \(key.at) \(key.area) \(key.row),\(key.col)") }
        for d in details.prefix(10) { print("  name \(d)") }
        XCTAssertEqual(missing.count + extra.count, 0, "cells that differ from the truth")
        XCTAssertEqual(differing, 0, "names that differ from the truth")
        XCTAssertEqual(unsure, 0, "names for champions in fewer than 3 frames")
        XCTAssertGreaterThanOrEqual(share, 0.90)
    }

    /// The name of the truth file: the snapshot name without its `DA_` prefix.
    private func displayRaw(_ name: String) -> String { name.hasPrefix("DA_") ? String(name.dropFirst(3)) : name }
}
