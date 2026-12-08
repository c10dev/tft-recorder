import XCTest
@testable import RecorderCore

final class AugmentNamesTests: XCTestCase {
    func testCleanAndKey() {
        XCTAssertEqual(AugmentNames.clean(". 적은 꾸러미"), "적은 꾸러미")
        XCTAssertEqual(AugmentNames.clean(" ·- '초 월  "), "초 월")
        XCTAssertEqual(AugmentNames.clean("U.R.F."), "U.R.F.", "the end keeps its marks")
        XCTAssertNil(AugmentNames.clean(" . , "))
        XCTAssertEqual(AugmentNames.key("초 월"), AugmentNames.key("초월"))
        XCTAssertEqual(AugmentNames.key("U.R.F"), "U.R.F", "marks stay")
        XCTAssertNotEqual(AugmentNames.key("엄청나게 이로운 효과!"), AugmentNames.key("엄청나게! 이로운! 효과!"))
    }

    func testCleanWritesRomanNumeralsWithI() {
        XCTAssertEqual(AugmentNames.clean("유리 대포 |I"), "유리 대포 II")
        XCTAssertEqual(AugmentNames.clean("유리 대포 ||"), "유리 대포 II")
        XCTAssertEqual(AugmentNames.clean("유리 대포II"), "유리 대포II")
        XCTAssertEqual(AugmentNames.clean("유리 대포 l"), "유리 대포 I")
        XCTAssertEqual(AugmentNames.clean("레벨 1"), "레벨 1")
        XCTAssertEqual(AugmentNames.clean("III"), "III", "the whole name")
        XCTAssertEqual(AugmentNames.clean("U.R.F |I"), "U.R.F II")
        XCTAssertEqual(AugmentNames.clean("ABC |I"), "ABC II")
        XCTAssertEqual(AugmentNames.clean("ABI"), "ABI", "no Hangul or space before the run")
    }

    func testLooksMisread() {
        XCTAssertTrue(AugmentNames.looksMisread("적은 꾸러미", as: "작은 꾸러미"))
        XCTAssertFalse(AugmentNames.looksMisread("초 월", as: "초월"), "same key")
        XCTAssertFalse(AugmentNames.looksMisread("유리 대포", as: "유리 대포 II"))
        XCTAssertFalse(AugmentNames.looksMisread("지팡이 제작자 I", as: "지팡이 제작자 II"))
        XCTAssertFalse(AugmentNames.looksMisread("유리 대포 II", as: "유리 대포 H"), "other length")
        XCTAssertFalse(AugmentNames.looksMisread("엄청나게 이로운 효과!", as: "엄청나게! 이로운! 효과!"))
        XCTAssertFalse(AugmentNames.looksMisread("가", as: "나"), "one of two letters is more than half")
        XCTAssertFalse(AugmentNames.looksMisread("고단수", as: "화력집"))
        XCTAssertFalse(AugmentNames.looksMisread("작은 꾸러", as: "작은 꾸러미"), "other length")
        XCTAssertFalse(AugmentNames.looksMisread("강화 2", as: "강화 3"), "other digit")
    }

    // MARK: settle

    private func seen(_ rows: [(String, Float)]) -> [AugmentNames.Seen] {
        rows.enumerated().map { AugmentNames.Seen(frame: $0.offset, name: $0.element.0, confidence: $0.element.1) }
    }

    private func settle(
        _ rows: [(String, Float)], close: Bool = true, same: Bool = true
    ) -> [AugmentNames.Fixed] {
        AugmentNames.settle(seen(rows), firstOffer: 0, lastOffer: rows.count - 1,
                            closeInTime: { _, _ in close }, sameCard: { _, _ in same })
    }

    private let good: [(String, Float)] = [("작은 꾸러미", 0.9), ("작은 꾸러미", 0.9), ("작은 꾸러미", 0.9)]

    func testNoisyReadingAtTheEndTakesTheGoodName() {
        let out = settle(good + [(". 적은 꾸러미", 0.3)])
        XCTAssertEqual(out.map(\.name), Array(repeating: "작은 꾸러미", count: 4))
        XCTAssertEqual(out.map(\.corrected), [false, false, false, true])
    }

    func testNoisyReadingAtTheStartIsFixedToo() {
        let out = settle([("주인공 바쁘", 0.2), ("주인공 바쁨", 0.9), ("주인공 바쁨", 0.9)])
        XCTAssertEqual(out.map(\.name), Array(repeating: "주인공 바쁨", count: 3))
        XCTAssertEqual(out.map(\.corrected), [true, false, false])
    }

    func testSpacingOfTheSameKeyIsOneName() {
        let out = settle([("초월", 0.9), ("초월", 0.9), ("초 월", 0.4)], same: false)
        XCTAssertEqual(out.map(\.name), ["초월", "초월", "초월"])
        XCTAssertEqual(out.map(\.corrected), [false, false, false])
    }

    func testRomanNumeralNoiseIsTheSameName() {
        let out = settle([("유리 대포 II", 1), ("유리 대포 II", 1), ("유리 대포 |I", 0.3)], same: false)
        XCTAssertEqual(out.map(\.name), Array(repeating: "유리 대포 II", count: 3))
    }

    func testTierNamesAreNeverJoined() {
        XCTAssertEqual(settle([("유리 대포", 1), ("유리 대포", 1), ("유리 대포 II", 0.3)]).map(\.corrected), [false, false, false])
        XCTAssertEqual(settle([("지팡이 제작자 II", 1), ("지팡이 제작자 II", 1), ("지팡이 제작자 I", 0.3)]).map(\.corrected),
                       [false, false, false])
        XCTAssertEqual(settle([("유리 대포", 1), ("유리 대포", 1), ("유리 대포", 1), ("유리 대포 ||", 1)]).map(\.corrected),
                       [false, false, false, false])
    }

    // One condition fails each time.

    func testOnlyOneReadingMayBeFixed() {
        XCTAssertEqual(settle(good + [("적은 꾸러미", 0.3), ("적은 꾸러미", 0.3)]).map(\.corrected), Array(repeating: false, count: 5))
    }

    func testOnlyAnEdgeReadingMayBeFixed() {
        XCTAssertEqual(settle(good + [("적은 꾸러미", 0.3)] + good).map(\.corrected), Array(repeating: false, count: 7))
    }

    func testConfidentReadingIsNotFixed() {
        XCTAssertEqual(settle(good + [("적은 꾸러미", 0.6)]).map(\.corrected), [false, false, false, false])
        XCTAssertEqual(settle(good + [("적은 꾸러미", 1.0)]).map(\.corrected), [false, false, false, false])
    }

    func testNeighborMustBeMoreConfident() {
        let weak: [(String, Float)] = [("작은 꾸러미", 0.3), ("작은 꾸러미", 0.3), ("작은 꾸러미", 0.3)]
        XCTAssertEqual(settle(weak + [("적은 꾸러미", 0.3)]).map(\.corrected), [false, false, false, false])
    }

    func testNeighborNeedsTwoReadings() {
        XCTAssertEqual(settle([("작은 꾸러미", 0.9), ("적은 꾸러미", 0.3)]).map(\.corrected), [false, false])
    }

    func testFarScreenshotIsNotJoined() {
        XCTAssertEqual(settle(good + [("적은 꾸러미", 0.3)], close: false).map(\.corrected), [false, false, false, false])
    }

    func testDifferentPictureIsNotJoined() {
        XCTAssertEqual(settle(good + [("적은 꾸러미", 0.3)], same: false).map(\.corrected), [false, false, false, false])
    }

    func testDifferentLengthIsNotJoined() {
        XCTAssertEqual(settle(good + [("작은 꾸러", 0.3)]).map(\.corrected), [false, false, false, false])
    }

    func testRealLookalikesAreNotJoined() {
        XCTAssertEqual(settle([("엄청나게 이로운 효과!", 1), ("엄청나게 이로운 효과!", 1), ("엄청나게 이로운 효과!", 1),
                               ("엄청나게! 이로운! 효과!", 1), ("엄청나게! 이로운! 효과!", 1)]).filter(\.corrected).count, 0)
        XCTAssertEqual(settle([("전사 수습생", 1), ("전사 수습생", 1), ("전사 수습생", 1), ("탱커 수습생", 0.5), ("탱커 수습생", 0.5)])
            .filter(\.corrected).count, 0)
        XCTAssertEqual(settle([("작은 꾸러미", 0.5), ("작은 꾸러미", 0.5), ("적은 꾸러미", 0.3), ("적은 꾸러미", 0.3), ("적은 꾸러미", 0.3)])
            .filter(\.corrected).count, 0)
    }

    func testCheapConditionsAreCheckedBeforeThePicture() {
        var calls = 0
        _ = AugmentNames.settle(seen(good + [("고단수", 0.3)]), firstOffer: 0, lastOffer: 3,
                                closeInTime: { _, _ in calls += 1; return true }, sameCard: { _, _ in calls += 1; return true })
        XCTAssertEqual(calls, 0)
    }

    func testUnreadNamesAreSkipped() {
        let out = settle([("작은 꾸러미", 0.9), (" . ", 0.1), ("작은 꾸러미", 0.9)])
        XCTAssertEqual(out.map(\.frame), [0, 2])
    }
}
