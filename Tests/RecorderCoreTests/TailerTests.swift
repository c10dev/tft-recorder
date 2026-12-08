import Foundation
import XCTest
@testable import RecorderCore

final class TailerTests: TempDirTestCase {
    private var lines: [String] = []
    private var closed = 0

    private func makeTailer(_ name: String = "TFT.log") -> LogTailer {
        LogTailer(
            path: tmp.appendingPathComponent(name).path,
            onLine: { [unowned self] in self.lines.append(String(decoding: $0, as: UTF8.self)) },
            onClosed: { [unowned self] in self.closed += 1 })
    }

    func testMissingFileWaitsWithoutError() throws {
        let tailer = makeTailer()
        tailer.poll()
        tailer.poll()
        XCTAssertEqual(lines, [])
        XCTAssertEqual(closed, 0)
        try write("a\n", to: "TFT.log")
        tailer.poll()
        XCTAssertEqual(lines, ["a"])
    }

    func testPartialLineWaitsForNewline() throws {
        let tailer = makeTailer()
        try write("one\ntw", to: "TFT.log")
        tailer.poll()
        XCTAssertEqual(lines, ["one"])
        try write("o\nthree", to: "TFT.log", append: true)
        tailer.poll()
        XCTAssertEqual(lines, ["one", "two"])
        try write("\n", to: "TFT.log", append: true)
        tailer.poll()
        XCTAssertEqual(lines, ["one", "two", "three"])
        tailer.poll()
        XCTAssertEqual(lines.count, 3)
    }

    func testCRLFIsStripped() throws {
        let tailer = makeTailer()
        try write("a\r\nb\r\n", to: "TFT.log")
        tailer.poll()
        XCTAssertEqual(lines, ["a", "b"])
    }

    func testLongLineAcrossChunks() throws {
        let tailer = makeTailer()
        let big = String(repeating: "x", count: 300_000)
        try write(big + "\nnext\n", to: "TFT.log")
        tailer.poll()
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].count, 300_000)
        XCTAssertEqual(lines[1], "next")
    }

    func testSmallBufferMovesAndGrows() throws {
        // 20-byte lines in a 64-byte buffer leave a partial line: the data moves. A 300-byte line grows it.
        let short = (0..<6).map { String(repeating: Character(UnicodeScalar(97 + $0)!), count: 19) }
        let long = String(repeating: "L", count: 300)
        let text = (short + [long, "end"]).joined(separator: "\n") + "\n"
        try write(text, to: "f.log")
        let fd = open(tmp.appendingPathComponent("f.log").path, O_RDONLY)
        defer { close(fd) }
        let splitter = LineSplitter(initialCapacity: 64, minRoom: 16)
        var got: [String] = []
        splitter.drain(fd: fd) { got.append(String(decoding: $0, as: UTF8.self)) }
        XCTAssertEqual(got, short + [long, "end"])
        XCTAssertGreaterThan(splitter.moveCount, 0)
        XCTAssertGreaterThan(splitter.growCount, 0)
        XCTAssertNil(splitter.readError)
    }

    func testReadFailureIsReported() throws {
        // A directory opens but cannot be read.
        let dir = tmp.appendingPathComponent("TFT.log")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertFalse(LogTailer.readFile(at: dir.path) { _ in })
        let tailer = makeTailer()
        tailer.poll()
        XCTAssertNotNil(tailer.error)
        XCTAssertEqual(lines, [])
        // A good file still reads fine.
        try write("a\n", to: "ok.log")
        XCTAssertTrue(LogTailer.readFile(at: tmp.appendingPathComponent("ok.log").path) { _ in })
    }

    func testRotationReadsRestOfOldFileThenNewFile() throws {
        let tailer = makeTailer()
        try write("old1\n", to: "TFT.log")
        tailer.poll()
        XCTAssertEqual(lines, ["old1"])
        // The game writes more, then restarts: the old file gets a new name and a new file appears.
        try write("old2\nold3\npartial", to: "TFT.log", append: true)
        try FileManager.default.moveItem(
            at: tmp.appendingPathComponent("TFT.log"), to: tmp.appendingPathComponent("TFT-backup-x.log"))
        try write("new1\nnew2\n", to: "TFT.log")
        tailer.poll()
        XCTAssertEqual(lines, ["old1", "old2", "old3", "new1", "new2"])
        XCTAssertEqual(closed, 1)
        try write("new3\n", to: "TFT.log", append: true)
        tailer.poll()
        XCTAssertEqual(lines.last, "new3")
        XCTAssertEqual(closed, 1)
    }

    func testRotationWithoutNewFileClosesAndWaits() throws {
        let tailer = makeTailer()
        try write("a\n", to: "TFT.log")
        tailer.poll()
        try FileManager.default.moveItem(
            at: tmp.appendingPathComponent("TFT.log"), to: tmp.appendingPathComponent("TFT-backup-x.log"))
        tailer.poll()
        XCTAssertEqual(closed, 1)
        try write("b\n", to: "TFT.log")
        tailer.poll()
        XCTAssertEqual(lines, ["a", "b"])
    }

    func testTruncationRestartsFromZero() throws {
        let tailer = makeTailer()
        try write("aaaa\nbbbb\n", to: "TFT.log")
        tailer.poll()
        try write("c\n", to: "TFT.log")  // Same inode, smaller size.
        tailer.poll()
        XCTAssertEqual(lines, ["aaaa", "bbbb", "c"])
        XCTAssertEqual(closed, 1)
    }

    func testReadFileDoesNotReportClose() throws {
        try write("x\ny\nz", to: "f.log")
        var got: [String] = []
        XCTAssertTrue(LogTailer.readFile(at: tmp.appendingPathComponent("f.log").path) {
            got.append(String(decoding: $0, as: UTF8.self))
        })
        XCTAssertEqual(got, ["x", "y"])  // The incomplete last line is not delivered.
        XCTAssertFalse(LogTailer.readFile(at: tmp.appendingPathComponent("none.log").path) { _ in })
    }
}
