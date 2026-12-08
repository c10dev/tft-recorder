import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import RecorderCore

/// The shop panel rules, on pictures that the tests draw themselves (no captured screens).
final class PanelTests: XCTestCase {
    func testPanelRules() {
        XCTAssertTrue(ShopRules.hasName([.empty, .name("가렌"), .unread, .empty, .empty]))
        XCTAssertFalse(ShopRules.hasName([.empty, .unread, .unread, .empty, .empty]))
        XCTAssertTrue(ShopRules.panelCoversShop(text: "판매 가격: 2골드"))
        XCTAssertTrue(ShopRules.panelCoversShop(text: "Sell 3"), "any kind of text")
        XCTAssertFalse(ShopRules.panelCoversShop(text: ""))
        XCTAssertFalse(ShopRules.panelCoversShop(text: " .:- "))
    }

    /// A 2560x1504 picture: dark, the level text, five shop slots of flat but different pictures
    /// (so that the shop counts as visible and every slot as empty), and optional panel text.
    private func screen(panelText: String?, slotsWithPictures: Bool = false) -> CGImage {
        let w = 2560, h = 1504
        let c = ImageTools.canvas(w, h)
        c.setFillColor(CGColor(red: 0.06, green: 0.11, blue: 0.13, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: Double(h) - r.maxY, width: r.width, height: r.height) }
        let amplitudes: [Double] = [0, 8, 16, 4, 12]
        for (i, a) in amplitudes.enumerated() {
            let r = flipped(HUDLayout.rect(HUDLayout.shopArt[i], width: w, height: h))
            let base = slotsWithPictures ? 0.5 : 0.4
            let spread = slotsWithPictures ? 0.4 : a / 255
            c.setFillColor(gray: base - spread, alpha: 1)
            c.fill(CGRect(x: r.minX, y: r.minY, width: r.width / 2, height: r.height))
            c.setFillColor(gray: base + spread, alpha: 1)
            c.fill(CGRect(x: r.midX, y: r.minY, width: r.width / 2, height: r.height))
        }
        func draw(_ text: String, in probe: CGRect) {
            let r = flipped(HUDLayout.rect(probe, width: w, height: h))
            let ns = NSGraphicsContext(cgContext: c, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ns
            let font = NSFont.systemFont(ofSize: r.height * 0.7, weight: .bold)
            (text as NSString).draw(at: NSPoint(x: r.minX + 6, y: r.minY + r.height * 0.1), withAttributes: [.font: font, .foregroundColor: NSColor.white])
            NSGraphicsContext.restoreGraphicsState()
        }
        draw("6 레벨", in: HUDLayout.level)
        if let panelText { draw(panelText, in: HUDLayout.salePanel) }
        return c.makeImage()!
    }

    func testSyntheticPanelTextIsReadFromTheRightPlace() throws {
        let image = screen(panelText: "판매 가격: 2골드")
        let crop = try XCTUnwrap(ImageTools.crop(image, HUDLayout.salePanel))
        let text = try HUDReader.text(crop, languages: ["ko-KR", "en-US"]).text
        XCTAssertTrue(ShopRules.panelCoversShop(text: text), "read: \(text)")
    }

    func testShopWithoutNamesUnderAPanelIsNotVisible() throws {
        let reader = HUDReader()
        let covered = try reader.read(screen(panelText: "판매 가격: 2골드")).reading
        XCTAssertNil(covered.shop, "all slots empty and text in the panel: the shop is covered")
        // Another kind of text covers the shop too.
        XCTAssertNil(try reader.read(screen(panelText: "Sell 3")).reading.shop)
    }

    func testBoughtOutShopWithoutPanelTextStaysVisible() throws {
        let read = try HUDReader().read(screen(panelText: nil)).reading
        XCTAssertEqual(read.shop, [.empty, .empty, .empty, .empty, .empty])
    }
}
