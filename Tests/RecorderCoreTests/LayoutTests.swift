import CoreGraphics
import Foundation
import XCTest
@testable import RecorderCore

final class LayoutTests: XCTestCase {
    func testReferenceSizeIsVerified() {
        XCTAssertEqual(HUDLayout.fit(width: 2560, height: 1504), .verified)
    }

    func testOtherSizesWithATitleBarAreSupported() {
        XCTAssertEqual(HUDLayout.fit(width: 2560, height: 1440), .supported)  // no bar
        XCTAssertEqual(HUDLayout.fit(width: 1920, height: 1128), .supported)  // bar 48
        XCTAssertEqual(HUDLayout.fit(width: 1280, height: 752), .supported)  // bar 32
        XCTAssertEqual(HUDLayout.fit(width: 2560, height: 1500), .supported)
    }

    func testTitleBarLimits() {
        // The game area of a 1000 wide window is 562.5 high. The bar may take 6 percent of the height:
        // 598 - 562.5 = 35.5 <= 35.88, but 599 - 562.5 = 36.5 > 35.94.
        XCTAssertEqual(HUDLayout.fit(width: 1000, height: 598), .supported)
        XCTAssertEqual(HUDLayout.fit(width: 1000, height: 599), .unsupported)
    }

    func testUnsupportedSizes() {
        XCTAssertEqual(HUDLayout.fit(width: 2560, height: 1600), .unsupported)  // bar too tall
        XCTAssertEqual(HUDLayout.fit(width: 2560, height: 1400), .unsupported)  // shorter than 16:9
        XCTAssertEqual(HUDLayout.fit(width: 1600, height: 1200), .unsupported)  // 4:3
        XCTAssertEqual(HUDLayout.fit(width: 0, height: 0), .unsupported)
        XCTAssertEqual(HUDLayout.fit(width: -5, height: 10), .unsupported)
    }

    func testRectOfTheReferenceWindowIsTheProbeRectScaled() {
        let k = 2560.0 / 2520.0
        let probe = HUDLayout.level
        let r = HUDLayout.rect(probe, width: 2560, height: 1504)
        XCTAssertEqual(r.minX, probe.minX * k, accuracy: 1e-9)
        XCTAssertEqual(r.minY, probe.minY * k, accuracy: 1e-9)
        XCTAssertEqual(r.width, probe.width * k, accuracy: 1e-9)
        XCTAssertEqual(r.height, probe.height * k, accuracy: 1e-9)
    }

    func testRectKeepsItsPlaceInTheGameArea() {
        // The same part of the game area at half the size: the title bar is 32 px high instead of 64.
        let big = HUDLayout.rect(HUDLayout.gold, width: 2560, height: 1504)
        let small = HUDLayout.rect(HUDLayout.gold, width: 1280, height: 752)
        XCTAssertEqual(small.minX, big.minX / 2, accuracy: 1e-9)
        XCTAssertEqual(small.minY - 32, (big.minY - 64) / 2, accuracy: 1e-9)
        XCTAssertEqual(small.width, big.width / 2, accuracy: 1e-9)
        // A window without a title bar starts the game area at 0.
        let bare = HUDLayout.rect(HUDLayout.gold, width: 2560, height: 1440)
        XCTAssertEqual(bare.minY, big.minY - 64, accuracy: 1e-9)
    }

    func testNewestOwnedIconIsTheRightmostOfACenteredRow() {
        let one = HUDLayout.ownedIcon(count: 1), two = HUDLayout.ownedIcon(count: 2), three = HUDLayout.ownedIcon(count: 3)
        XCTAssertEqual(one.minX, 646.5, accuracy: 1e-9)
        XCTAssertEqual(two.minX, 671.5, accuracy: 1e-9)
        XCTAssertEqual(three.minX, 696.5, accuracy: 1e-9)
        XCTAssertEqual(one.width, 48)
    }

    func testOfferWindowsAreSquaresAroundTheCardCenter() {
        let windows = HUDLayout.offerIconWindows(slot: 0)
        XCTAssertEqual(windows.count, 7 * 5 * 7)
        XCTAssertTrue(windows.allSatisfy { $0.width == $0.height })
    }

    // MARK: Text cleanup

    func testStageText() {
        XCTAssertEqual(HUDText.stage("3-3"), "3-3")
        XCTAssertEqual(HUDText.stage(" > 3-3 "), "3-3")
        XCTAssertEqual(HUDText.stage("x 5-5"), "5-5")
        XCTAssertNil(HUDText.stage("85"))
        XCTAssertNil(HUDText.stage("3-33"))
        XCTAssertNil(HUDText.stage(""))
    }

    func testLevelXpAndGoldText() {
        XCTAssertEqual(HUDText.level("6 레벨"), 6)
        XCTAssertEqual(HUDText.level("10레벨"), 10)
        XCTAssertNil(HUDText.level("레벨"))
        XCTAssertNil(HUDText.level("Lv 6 레벨"))
        XCTAssertEqual(HUDText.xp("6/36"), "6/36")
        XCTAssertEqual(HUDText.xp("| / 2"), "1/2")
        XCTAssertNil(HUDText.xp("6/"))
        XCTAssertEqual(HUDText.gold("57"), 57)
        XCTAssertEqual(HUDText.gold("100"), 100)
        XCTAssertNil(HUDText.gold("5"))
        XCTAssertNil(HUDText.gold("1000"))
        XCTAssertTrue(HUDText.hasPickPrompt("하나 선택"))
        XCTAssertTrue(HUDText.hasPickPrompt("하나선택"))
        XCTAssertFalse(HUDText.hasPickPrompt("선택"))
        XCTAssertEqual(HUDText.shopName("바이."), "바이")
    }

    func testGoldRejectsLeadingZero() {
        XCTAssertNil(HUDText.gold("00"))
        XCTAssertNil(HUDText.gold("05"))
        XCTAssertEqual(HUDText.gold("10"), 10)
    }

    func testRepeatedGold() {
        XCTAssertEqual(GoldRules.repeated("00000", copies: 5, digits: 1...1), 0)
        XCTAssertEqual(GoldRules.repeated("8 8 8 8 8", copies: 5, digits: 1...1), 8)
        XCTAssertEqual(GoldRules.repeated("O l | I o", copies: 5, digits: 1...1), nil, "O and 1 mixed")
        XCTAssertEqual(GoldRules.repeated("I l | I I", copies: 5, digits: 1...1), 1)
        XCTAssertNil(GoldRules.repeated("5858585858", copies: 5, digits: 1...1))
        XCTAssertEqual(GoldRules.repeated("58 58 58", copies: 3, digits: 2...3), 58)
        XCTAssertNil(GoldRules.repeated("58 58 59", copies: 3, digits: 2...3))
        XCTAssertNil(GoldRules.repeated("8888", copies: 5, digits: 1...1))
        XCTAssertNil(GoldRules.repeated("050505", copies: 3, digits: 2...3))
        XCTAssertEqual(GoldRules.repeated("100100100", copies: 3, digits: 2...3), 100)
        XCTAssertNil(GoldRules.repeated("", copies: 3, digits: 2...3))
    }

    func testLoneDigitInkRange() {
        XCTAssertTrue(GoldRules.isLoneDigit(inkFrom: 16, to: 30, width: 67))
        XCTAssertTrue(GoldRules.isLoneDigit(inkFrom: 18, to: 26, width: 67))
        XCTAssertFalse(GoldRules.isLoneDigit(inkFrom: 7, to: 38, width: 67))
        XCTAssertFalse(GoldRules.isLoneDigit(inkFrom: 9, to: 34, width: 67))
        XCTAssertFalse(GoldRules.isLoneDigit(inkFrom: 999, to: -1, width: 67), "no ink")
    }

    func testRepeatedShopName() {
        XCTAssertEqual(ShopRules.repeatedName("멜멜멜멜"), "멜")
        XCTAssertEqual(ShopRules.repeatedName("멜 멜 멜 멜"), "멜")
        XCTAssertEqual(ShopRules.repeatedName("애니 애니 애니 애니"), "애니")
        XCTAssertEqual(ShopRules.repeatedName("애니애니애니애니"), "애니")
        XCTAssertEqual(ShopRules.repeatedName("미스 포츈 미스 포츈 미스 포츈 미스 포츈"), "미스 포츈")
        XCTAssertNil(ShopRules.repeatedName("애니 애니 애니"))
        XCTAssertNil(ShopRules.repeatedName("애니 애니 애니 바드"))
        XCTAssertNil(ShopRules.repeatedName("멜멜멜"))
        XCTAssertNil(ShopRules.repeatedName(""))
    }

    func testShopSlotRules() {
        XCTAssertEqual(ShopRules.slots(names: ["a", "", "c", "", "e"], deviations: [30, 30, 24.9, 3, 25]),
                       [.name("a"), .unread, .empty, .empty, .name("e")])
        XCTAssertFalse(ShopRules.isVisible(levelTextSeen: false, deviations: [30, 40, 50, 60, 70]))
        XCTAssertFalse(ShopRules.isVisible(levelTextSeen: true, deviations: [3, 2, 1, 3, 2]))
        XCTAssertFalse(ShopRules.isVisible(levelTextSeen: true, deviations: [20, 21, 22, 20, 23]))
        XCTAssertTrue(ShopRules.isVisible(levelTextSeen: true, deviations: [20, 40, 22, 20, 23]))
        let art = [UInt8](repeating: 100, count: 1150)
        var near = art
        near[0] = 106  // mean difference far below 6
        var far = art
        for i in 0..<1150 { far[i] = 120 }
        let slots: [ShopSlot] = [.unread, .unread, .unread, .empty, .name("x")]
        let previous: [ShopSlot] = [.name("a"), .name("b"), .unread, .name("d"), .name("e")]
        let merged = ShopRules.inherit(
            slots, art: [near, far, near, near, near], previousSlots: previous, previousArt: [art, art, art, art, art])
        XCTAssertEqual(merged, [.name("a"), .unread, .unread, .empty, .name("x")])
        XCTAssertEqual(ShopRules.inherit(slots, art: [near, near, near, near, near], previousSlots: nil, previousArt: nil), slots)
    }

    // MARK: G7, G9

    func testLevelRange() {
        XCTAssertEqual(HUDText.level("1 레벨"), 1)
        XCTAssertEqual(HUDText.level("11 레벨"), 11)
        XCTAssertNil(HUDText.level("0 레벨"))
        XCTAssertNil(HUDText.level("12 레벨"))
        XCTAssertNil(HUDText.level("99레벨"))
    }

    func testShopNameCleaning() {
        XCTAssertEqual(HUDText.shopName("•바이."), "바이")
        XCTAssertEqual(HUDText.shopName(" -- 레나타 글라스크 :: "), "레나타 글라스크")
        XCTAssertEqual(HUDText.shopName("트위스티드•페이트"), "트위스티드 페이트")
        XCTAssertEqual(HUDText.shopName("미스  포츈"), "미스 포츈")
        XCTAssertEqual(HUDText.shopName("U.R.F"), "U.R.F")
        XCTAssertEqual(HUDText.shopName("..."), "")
    }

    func testEditDistanceAndSameName() {
        XCTAssertEqual(HUDText.editDistance("바이", "바이"), 0)
        XCTAssertEqual(HUDText.editDistance("트위스티드", "트위스티도"), 1)
        XCTAssertEqual(HUDText.editDistance("abc", "xyz"), 3)
        XCTAssertTrue(ShopRules.sameName("트위스티드 페이트", "트위스티도 페이트"))
        XCTAssertFalse(ShopRules.sameName("바이", "바위"), "shorter than 4 characters")
        XCTAssertFalse(ShopRules.sameName("레나타 글라스크", "레나타 글라스크스크"))
        XCTAssertTrue(ShopRules.sameName("가렌", "가렌"))
    }

    func testJitteredNameOfTheSamePictureKeepsThePreviousName() {
        let art = [[UInt8]](repeating: [UInt8](repeating: 90, count: 1150), count: 5)
        let previous: [ShopSlot] = [.name("트위스티드 페이트"), .name("바이"), .empty, .empty, .empty]
        let now: [ShopSlot] = [.name("트위스티도 페이트"), .name("바위"), .empty, .empty, .empty]
        XCTAssertEqual(
            ShopRules.inherit(now, art: art, previousSlots: previous, previousArt: art),
            [.name("트위스티드 페이트"), .name("바위"), .empty, .empty, .empty])
        // A different picture is a different card.
        var other = art
        other[0] = [UInt8](repeating: 200, count: 1150)
        XCTAssertEqual(ShopRules.inherit(now, art: other, previousSlots: previous, previousArt: art)[0], .name("트위스티도 페이트"))
    }
}
