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

    // MARK: OfferRules

    func testTextLevel() {
        XCTAssertEqual(OfferRules.textLevel([]), 0)
        XCTAssertEqual(OfferRules.textLevel([7]), 7)
        // 1000 pixels: the position is 997, so three bright pixels give the level.
        let pixels = [UInt8](repeating: 10, count: 997) + [229, 230, 231]
        XCTAssertEqual(OfferRules.textLevel(pixels.shuffled()), 229)
        XCTAssertEqual(OfferRules.textLevel([UInt8](repeating: 10, count: 998) + [229, 230]), 10, "two bright pixels are noise")
    }

    func testFadingNeedsTheMedianOfThreeSlotsBelowTheLevel() {
        XCTAssertFalse(OfferRules.isFading(levels: [229, 230, 231]), "clear")
        XCTAssertTrue(OfferRules.isFading(levels: [217, 210, 200]), "fading")
        XCTAssertFalse(OfferRules.isFading(levels: [100, 229, 230]), "one dark slot only")
        XCTAssertTrue(OfferRules.isFading(levels: [100, 90, 230]))
        XCTAssertFalse(OfferRules.isFading(levels: [224, 224, 224]), "the level itself is clear")
        XCTAssertTrue(OfferRules.isFading(levels: [223, 223, 223]))
        XCTAssertFalse(OfferRules.isFading(levels: []))
        XCTAssertFalse(OfferRules.isFading(levels: [10, 10]))
    }

    // MARK: settle

    /// One row of one slot: name, confidence, fading, time in ms. The frame number is the row index.
    private typealias Row = (name: String, confidence: Float, fading: Bool, at: Int64)

    private func clear(_ name: String, at: Int64, _ confidence: Float = 0.9) -> Row { (name, confidence, false, at) }
    private func fade(_ name: String, at: Int64, _ confidence: Float = 0.3) -> Row { (name, confidence, true, at) }

    /// `extraClear` are clear screenshots in other slots only: (frame, at).
    private func settle(
        _ rows: [Row], extraClear: [(frame: Int, at: Int64)] = [], same: Bool = true
    ) -> [AugmentNames.Fixed] {
        let seen = rows.enumerated().map {
            AugmentNames.Seen(frame: $0.offset, at: $0.element.at, name: $0.element.name,
                              confidence: $0.element.confidence, fading: $0.element.fading)
        }
        let clearFrames = (rows.enumerated().filter { !$0.element.fading }.map { (frame: $0.offset, at: $0.element.at) }
            + extraClear).sorted { $0.at < $1.at }
        return AugmentNames.settle(seen, clearFrames: clearFrames, sameCard: { _, _ in same })
    }

    func testFadingReadingBeforeAClearScreenshotIsDropped() {
        let out = settle([fade("간은 도", at: 0), clear("작은 꾸러미", at: 500), clear("작은 꾸러미", at: 1000)])
        XCTAssertEqual(out.map(\.frame), [1, 2])
        XCTAssertEqual(out.map(\.name), ["작은 꾸러미", "작은 꾸러미"])
    }

    func testAppearingCardIsDroppedByAClearScreenshotOfAnotherSlot() {
        let out = settle([fade("간은 도", at: 0)], extraClear: [(frame: 5, at: 400)])
        XCTAssertEqual(out, [])
    }

    func testDropBoundaryIsOneSecondAfter() {
        XCTAssertEqual(settle([fade("간은 도", at: 0), clear("작은 꾸러미", at: 1000)]).map(\.frame), [1])
        XCTAssertEqual(settle([fade("간은 도", at: 0), clear("작은 꾸러미", at: 1001)]).map(\.frame), [0, 1])
    }

    func testFadingOutCardTakesTheEarlierClearName() {
        let out = settle([clear("작은 꾸러미", at: 0), clear("작은 꾸러미", at: 500), fade(". 적은 꾸러미", at: 1000)])
        XCTAssertEqual(out.map(\.name), Array(repeating: "작은 꾸러미", count: 3))
        XCTAssertEqual(out.map(\.corrected), [false, false, true])
    }

    func testFixBoundaryIsOneSecondBefore() {
        XCTAssertEqual(settle([clear("작은 꾸러미", at: 0), fade("적은 꾸러미", at: 1000)]).map(\.corrected), [false, true])
        XCTAssertEqual(settle([clear("작은 꾸러미", at: 0), fade("적은 꾸러미", at: 1001)]).map(\.corrected), [false, false])
    }

    func testFixUsesTheNearestClearReading() {
        let out = settle([clear("절정", at: 0), clear("초월", at: 400), fade("초 윌", at: 900)])
        XCTAssertEqual(out.last, AugmentNames.Fixed(frame: 2, name: "초월", corrected: true))
    }

    func testAddsTier() {
        XCTAssertTrue(AugmentNames.addsTier("유리 대포 II", to: "유리 대포"))
        XCTAssertTrue(AugmentNames.addsTier("고단수 III", to: "고단수 II"))
        XCTAssertTrue(AugmentNames.addsTier("영웅 꾸러미++", to: "영웅 꾸러미+"))
        XCTAssertFalse(AugmentNames.addsTier("유리 대포", to: "유리 대포 II"))
        XCTAssertFalse(AugmentNames.addsTier("유리 대포", to: "유리 대포"))
        XCTAssertFalse(AugmentNames.addsTier("유리 대포 !", to: "유리 대포"))
    }

    func testDifferentPictureKeepsTheName() {
        let out = settle([clear("작은 꾸러미", at: 0), fade("고단수", at: 500)], same: false)
        XCTAssertEqual(out.map(\.name), ["작은 꾸러미", "고단수"])
        XCTAssertEqual(out.map(\.corrected), [false, false])
    }

    func testNoEarlierClearReadingOfTheSlotKeepsTheName() {
        // The earlier clear screenshot belongs to another slot only.
        let out = settle([fade("고단수", at: 500)], extraClear: [(frame: 9, at: 0)])
        XCTAssertEqual(out.map(\.name), ["고단수"])
        XCTAssertEqual(out.map(\.corrected), [false])
    }

    func testTwoFadingScreenshotsInARow() {
        // Both fade out after a clear one: the nearest clear reading fixes both.
        let out = settle([clear("작은 꾸러미", at: 0), fade("적은 꾸러미", at: 400), fade("간은 도", at: 800)])
        XCTAssertEqual(out.map(\.name), ["작은 꾸러미", "작은 꾸러미", "작은 꾸러미"])
        XCTAssertEqual(out.map(\.corrected), [false, true, true])
        // Both appear before a clear one: both are dropped.
        let appear = settle([fade("간은 도", at: 0), fade("적은 도", at: 400), clear("작은 꾸러미", at: 800)])
        XCTAssertEqual(appear.map(\.frame), [2])
    }

    func testClearReadingsAreNeverJoined() {
        let pairs: [(String, String)] = [
            ("전사 수습생", "탱커 수습생"), ("유리 대포", "유리 대포 II"),
            ("엄청나게 이로운 효과!", "엄청나게! 이로운! 효과!"), ("작은 꾸러미", "적은 꾸러미"),
        ]
        for (a, b) in pairs {
            let out = settle([clear(a, at: 0), clear(a, at: 500), clear(b, at: 1000), clear(b, at: 1500)])
            XCTAssertEqual(out.map(\.name), [a, a, b, b], a)
            XCTAssertEqual(out.filter(\.corrected).count, 0, a)
        }
    }

    func testSpacingOfTheSameKeyIsOneName() {
        let out = settle([clear("초월", at: 0), clear("초월", at: 500), clear("초 월", at: 1000, 0.4)], same: false)
        XCTAssertEqual(out.map(\.name), ["초월", "초월", "초월"])
        XCTAssertEqual(out.map(\.corrected), [false, false, false])
    }

    func testRomanNumeralNoiseIsTheSameName() {
        let out = settle([clear("유리 대포 II", at: 0, 1), clear("유리 대포 II", at: 500, 1), clear("유리 대포 |I", at: 1000, 0.3)])
        XCTAssertEqual(out.map(\.name), Array(repeating: "유리 대포 II", count: 3))
    }

    func testClearReadingsVoteBeforeFadingOnes() {
        // The fading spelling is more frequent, but the key has a clear reading.
        let out = settle([clear("초월", at: 0), fade("초 월", at: 3000), fade("초 월", at: 3500), fade("초 월", at: 4000)], same: false)
        XCTAssertEqual(out.map(\.name), ["초월", "초월", "초월", "초월"])
        // A key with only fading readings uses them.
        let only = settle([fade("초 월", at: 0), fade("초월", at: 3000), fade("초월", at: 6000)], same: false)
        XCTAssertEqual(only.map(\.name), ["초월", "초월", "초월"])
    }

    func testUnreadNamesAreSkipped() {
        let out = settle([clear("작은 꾸러미", at: 0), clear(" . ", at: 500), clear("작은 꾸러미", at: 1000)])
        XCTAssertEqual(out.map(\.frame), [0, 2])
    }

    func testPictureIsOnlyCheckedForAFadingFixCandidate() {
        var calls = 0
        let seen = [AugmentNames.Seen(frame: 0, at: 0, name: "작은 꾸러미", confidence: 1, fading: false),
                    AugmentNames.Seen(frame: 1, at: 500, name: "다른 이름", confidence: 1, fading: false)]
        _ = AugmentNames.settle(seen, clearFrames: [(0, 0), (1, 500)], sameCard: { _, _ in calls += 1; return true })
        XCTAssertEqual(calls, 0)
    }
}
