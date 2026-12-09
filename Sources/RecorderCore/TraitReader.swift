import CoreGraphics
import Foundation
import Vision

// MARK: - Model

/// Colour class of the trait icon. `off` is a trait that is not active yet.
/// `covered` means that something hides the line.
public enum TraitTier: String, Sendable { case off, bronze, silver, gold, unique, other, covered }

/// One line of the trait panel. `slot` is 1...9 from the top.
/// A `covered` line has no name and no count.
public struct TraitRow: Equatable, Sendable {
    public var slot: Int
    public var tier: TraitTier
    public var name: String?
    public var count: Int?

    public init(slot: Int, tier: TraitTier, name: String? = nil, count: Int? = nil) {
        self.slot = slot
        self.tier = tier
        self.name = name
        self.count = count
    }
}

// MARK: - Rules (pure)

public enum TraitRules {
    /// Version of the reading rules. A change makes the stored traits stale.
    public static let version = 1

    private static func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tolerance: Int) -> Bool {
        abs(a.0 - b.0) <= tolerance && abs(a.1 - b.1) <= tolerance && abs(a.2 - b.2) <= tolerance
    }

    /// Tier of a line from three mean colours (red, green, blue): the icon `fill`, its outline `out`,
    /// and the wider `line` area. Nil for an empty line. `covered` for a colour that fits nothing.
    public static func tier(fill: (Int, Int, Int), out: (Int, Int, Int), line: (Int, Int, Int)) -> TraitTier? {
        if near(fill, (27, 37, 38), 4), near(out, (27, 37, 38), 4), near(line, (48, 58, 46), 8) { return nil }
        if near(fill, (22, 23, 23), 4), near(out, (37, 39, 40), 5) { return .off }
        if near(fill, (109, 78, 53), 14), near(out, (46, 29, 20), 8) { return .bronze }
        // A bronze icon under the mouse is brighter.
        if near(fill, (158, 111, 75), 10), near(out, (64, 41, 28), 8) { return .bronze }
        if near(fill, (127, 153, 155), 25), near(out, (44, 54, 54), 10) { return .silver }
        if near(fill, (149, 124, 63), 9), near(out, (54, 44, 20), 8) { return .gold }
        if fill.0 >= 195, near(fill, (222, 138, 70), 30), near(out, (51, 27, 6), 10) { return .unique }
        if max(fill.0, fill.1, fill.2) >= 90, max(out.0, out.1, out.2) <= 65 { return .other }
        return .covered
    }

    /// Name of a trait from the text that was read. Marks at both ends go. Inner marks stay.
    /// A first `l` before a lowercase letter is an `I`. Nil if nothing is left.
    public static func name(_ raw: String) -> String? {
        var chars = Array(raw)
        func keep(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        while let first = chars.first, !keep(first) { chars.removeFirst() }
        while let last = chars.last, !keep(last) { chars.removeLast() }
        var text = String(chars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let letters = Array(text)
        if letters.count >= 2, letters[0] == "l", letters[1].isASCII, letters[1].isLowercase, letters[1].isLetter {
            text = "I" + String(letters.dropFirst())
        }
        return text.isEmpty ? nil : text
    }

    /// The name that three of the texts agree on. `read` gives the cleaned text of one reading (nil or empty:
    /// nothing read). It stops at the third equal text. After all `count` readings, exactly two equal texts
    /// are taken too. A name with a parenthesis is nil.
    public static func vote(count: Int, read: (Int) throws -> String?) rethrows -> String? {
        var seen: [String] = []
        var name: String?
        for i in 0..<count {
            guard let text = try read(i), !text.isEmpty else { continue }
            if seen.filter({ $0 == text }).count == 2 {
                name = text
                break
            }
            seen.append(text)
        }
        if name == nil, seen.count == 2, seen[0] == seen[1] { name = seen[0] }
        if let n = name, n.contains("(") || n.contains(")") { return nil }
        return name
    }

    public static func vote(_ texts: [String?]) -> String? { vote(count: texts.count) { texts[$0] } }

    /// The count that two layouts agree on. `read` gives the value of one layout, or nil. After all layouts
    /// a value that was read only once is taken if it is the only one. An inactive line shows 4 at most.
    public static func countVote(layouts: Int, active: Bool, read: (Int) throws -> Int?) rethrows -> Int? {
        var seen: [Int] = []
        for i in 0..<layouts {
            guard let value = try read(i), active || value <= 4 else { continue }
            if seen.contains(value) { return value }
            seen.append(value)
        }
        return seen.count == 1 ? seen[0] : nil
    }

    /// True if the mean colour under the ninth line is not the empty ground: the page button of page 2.
    public static func isSecondPage(badge: (Int, Int, Int)) -> Bool {
        !near(badge, (27, 37, 38), 4)
    }

    /// A name that is in one screenshot only is dropped (tier and count stay) if another name of the match is in
    /// three or more screenshots and one contains the other or they differ by one character.
    /// It is also dropped next to a covered line: what covers that line can cut the letters of this one.
    public static func settleNames(_ frames: [[TraitRow]]) -> [[TraitRow]] {
        var seen: [String: Int] = [:]
        for frame in frames {
            for name in Set(frame.compactMap(\.name)) { seen[name, default: 0] += 1 }
        }
        let common = seen.filter { $0.value >= 3 }.map(\.key)
        return frames.map { frame in
            let covered = Set(frame.filter { $0.tier == .covered }.map(\.slot))
            return frame.map { row in
                guard let name = row.name, seen[name] == 1,
                      covered.contains(row.slot - 1) || covered.contains(row.slot + 1)
                        || common.contains(where: { $0.contains(name) || name.contains($0) || HUDText.editDistance($0, name) == 1 })
                else { return row }
                var r = row
                r.name = nil
                return r
            }
        }
    }

    /// The lines of the panel from the nine lines that were read (nil: empty line). Nil if the panel is not
    /// visible or the lines do not look like the panel.
    public static func panel(_ rows: [TraitRow?]) -> [TraitRow]? {
        guard rows.count == 9 else { return nil }
        // A line of another colour without a name or count is a covered line.
        let lines: [TraitRow?] = rows.map { row in
            guard var r = row, r.tier == .other, r.name == nil || r.count == nil else { return row }
            r.tier = .covered
            r.name = nil
            r.count = nil
            return r
        }
        if lines.allSatisfy({ $0?.tier == .covered }) { return nil }
        // Below the first empty line only covered lines may be (a tooltip). They are dropped.
        var kept: [TraitRow] = []
        var emptySeen = false
        for line in lines {
            guard let row = line else {
                emptySeen = true
                continue
            }
            if emptySeen {
                if row.tier != .covered { return nil }
            } else {
                kept.append(row)
            }
        }
        // An active line cannot be below a line that is not active.
        var offSeen = false
        for row in kept {
            if row.tier == .off {
                offSeen = true
            } else if row.tier != .covered, offSeen {
                return nil
            }
        }
        if !kept.isEmpty, kept.allSatisfy({ $0.tier == .covered }) { return nil }
        // The same name twice is a misread of the second line.
        var names = Set<String>()
        for i in kept.indices {
            guard let name = kept[i].name else { continue }
            if !names.insert(name).inserted {
                kept[i].name = nil
                kept[i].count = nil
            }
        }
        return kept
    }

    private static func tierWord(_ tier: TraitTier) -> String {
        switch tier {
        case .bronze: return "브론즈"
        case .silver: return "실버"
        case .gold: return "골드"
        case .unique: return "고유"
        default: return "활성"
        }
    }

    /// The lines that `show` prints for one round. Empty input gives no lines.
    public static func describe(_ rows: [TraitRow]) -> [String] {
        func item(_ r: TraitRow) -> String { "\(r.name ?? "?") \(r.count.map(String.init) ?? "?")" }
        let active = rows.filter { $0.tier != .off && $0.tier != .covered }
        let inactive = rows.filter { $0.tier == .off }
        let covered = rows.filter { $0.tier == .covered }.count
        var lines: [String] = []
        if !active.isEmpty {
            lines.append("시너지: " + active.map { "\(item($0)) (\(tierWord($0.tier)))" }.joined(separator: ", "))
        }
        if !inactive.isEmpty {
            lines.append("시너지(비활성): " + inactive.map(item).joined(separator: ", "))
        }
        if covered > 0 { lines.append("시너지 일부가 가려져 \(covered)줄을 읽지 못했습니다.") }
        return lines
    }
}

// MARK: - Reading

/// Reads the trait panel (the list at the left edge of the board) from a screenshot.
/// Coordinates are pixels of the 2560x1504 reference window.
enum TraitReader {
    /// Narrower windows give no reading.
    static let minimumWidth = 1920
    static let pitch = 70.6
    static let firstCentre = 448.0
    /// The part of the reference window that holds the panel.
    static let region = (x: 80, y: 410, width: 330, height: 700)

    /// A bitmap of the panel region. Positions are in reference pixels.
    struct Panel {
        let context: CGContext
        let image: CGImage

        init?(_ bitmap: CGImage) {
            let c = ImageTools.canvas(bitmap.width, bitmap.height)
            c.draw(bitmap, in: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
            guard let image = c.makeImage() else { return nil }
            context = c
            self.image = image
        }

        /// Mean red, green and blue of a rectangle.
        func mean(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> (Int, Int, Int) {
            guard let d = context.data?.assumingMemoryBound(to: UInt8.self) else { return (0, 0, 0) }
            let bytesPerRow = context.bytesPerRow
            var r = 0, g = 0, b = 0
            for yy in (y - region.y)..<(y - region.y + h) {
                for xx in (x - region.x)..<(x - region.x + w) {
                    let i = yy * bytesPerRow + xx * 4
                    r += Int(d[i])
                    g += Int(d[i + 1])
                    b += Int(d[i + 2])
                }
            }
            let n = w * h
            return (r / n, g / n, b / n)
        }

        func crop(_ x: Int, _ y: Int, _ w: Int, _ h: Int) -> CGImage? {
            image.cropping(to: CGRect(x: x - region.x, y: y - region.y, width: w, height: h))
        }
    }

    /// The panel region of a decoded screenshot, at reference scale. The reference size is cropped
    /// without resampling. Another size is cropped like `HUDLayout.rect` does and scaled.
    static func panel(of image: CGImage) -> Panel? {
        let reference = image.width == HUDLayout.referenceWidth && image.height == HUDLayout.referenceHeight
        if reference {
            return image.cropping(to: CGRect(x: region.x, y: region.y, width: region.width, height: region.height))
                .flatMap(Panel.init)
        }
        let scale = Double(image.width) / Double(HUDLayout.referenceWidth)
        let bar = HUDLayout.titleBarHeight(width: image.width, height: image.height)
        let source = CGRect(
            x: Double(region.x) * scale, y: bar + (Double(region.y) - 64) * scale,
            width: Double(region.width) * scale, height: Double(region.height) * scale)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !source.isEmpty, let part = image.cropping(to: source) else { return nil }
        let c = ImageTools.canvas(region.width, region.height)
        c.draw(part, in: CGRect(x: 0, y: 0, width: region.width, height: region.height))
        return c.makeImage().flatMap(Panel.init)
    }

    static func read(frameAt url: URL) throws -> [TraitRow]? {
        guard let image = ImageTools.load(url) else { throw FrameReadError("화면을 열 수 없습니다") }
        if HUDLayout.fit(width: image.width, height: image.height) == .unsupported {
            throw FrameReadError("지원하지 않는 창 크기입니다")
        }
        // The reading is not measured on small windows.
        if image.width < minimumWidth { return nil }
        // Another player's board shows that player's traits and hides the own bar. No level text: no panel.
        guard let levelCrop = ImageTools.crop(image, HUDLayout.level),
              try HUDReader.text(levelCrop, languages: ["ko-KR", "en-US"]).text.contains("레벨")
        else { return nil }
        guard let panel = panel(of: image) else { throw FrameReadError("시너지 영역을 자를 수 없습니다") }
        return try rows(of: panel)
    }

    static func rows(of panel: Panel) throws -> [TraitRow]? {
        var lines: [TraitRow?] = []
        for k in 0..<9 {
            let cy = Int((firstCentre + pitch * Double(k)).rounded())
            let fill = panel.mean(91, cy - 5, 5, 10)
            let out = panel.mean(84, cy - 4, 3, 8)
            let line = panel.mean(107, cy - 8, 8, 16)
            let tier = TraitRules.tier(fill: fill, out: out, line: line)
            // Page 1 shows the page button only below nine full lines. A button below an empty line means page 2.
            // Below a covered line the page is not clear, so the screen is not read either.
            if k == 8, tier == nil || tier == .covered,
               TraitRules.isSecondPage(badge: panel.mean(84, 1084, 5, 8))
            {
                return nil
            }
            guard let tier else {
                lines.append(nil)
                continue
            }
            if tier == .covered {
                lines.append(TraitRow(slot: k + 1, tier: .covered))
                continue
            }
            let active = tier != .off
            let name = try nameText(panel, centre: cy, active: active)
            let digits = active
                ? panel.crop(147, cy - 20, 29, 30) : panel.crop(149, cy + 1, 14, 19)
            let count = try digits.flatMap { try count(in: $0, active: active) }
            lines.append(TraitRow(slot: k + 1, tier: tier, name: name, count: count))
        }
        return TraitRules.panel(lines)
    }

    // MARK: Vision

    /// Text of an image, left to right.
    private static func recognize(_ image: CGImage, languages: [String]) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            .compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    /// The name line of one row, enlarged on the plain background.
    private static func nameLine(
        _ panel: Panel, centre: Int, active: Bool, width: Int, up: Int, height: Int, zoom: Int, languages: [String]
    ) throws -> String {
        // The trait tooltip begins at about x 337: the name crop ends at 334.
        let left = active ? 178 : 148
        guard let g = panel.crop(left, centre - up, min(width, 334 - left), height) else { return "" }
        let c = ImageTools.canvas(g.width * zoom + 120, g.height * zoom + 120)
        c.setFillColor(ImageTools.background)
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.draw(g, in: CGRect(x: 60, y: 60, width: g.width * zoom, height: g.height * zoom))
        guard let enlarged = c.makeImage() else { return "" }
        return try recognize(enlarged, languages: languages)
    }

    /// The name of a row: seven crops vote, see `TraitRules.vote`. A text with two or more ASCII letters
    /// is read again with English only, and counts as empty if that is not plain ASCII.
    static func nameText(_ panel: Panel, centre cy: Int, active: Bool) throws -> String? {
        let crops = [(220, 30, 30, 3), (150, 30, 30, 3), (220, 30, 30, 2), (110, 32, 33, 4), (220, 31, 32, 4),
                     (150, 32, 33, 2), (140, 30, 31, 3)]
        func line(_ crop: (Int, Int, Int, Int), _ languages: [String]) throws -> String {
            try nameLine(
                panel, centre: cy, active: active, width: crop.0, up: crop.1, height: crop.2, zoom: crop.3,
                languages: languages)
        }
        return try TraitRules.vote(count: crops.count) { i in
            var text = try line(crops[i], ["ko-KR", "en-US"])
            if text.filter({ $0.isASCII && $0.isLetter }).count >= 2 {
                text = try line(crops[i], ["en-US"])
                if !text.allSatisfy(\.isASCII) { text = "" }
            }
            return TraitRules.name(text)
        }
    }

    // MARK: Count

    /// The number when the text is the same one or two digits `copies` times. A `!` counts as a 1.
    /// 0 is not a count.
    static func repeated(_ raw: String, copies: Int) -> Int? {
        let text = raw.replacingOccurrences(of: "!", with: "1")
        guard let value = GoldRules.repeated(text, copies: copies, digits: 1...2), value > 0 else { return nil }
        return value
    }

    /// The bright areas of a digit crop. `spread` is the contrast. `glyphs` are the boxes (left, top, right, bottom)
    /// of the height of a digit that touch neither the left nor the right edge.
    static func ink(in image: CGImage, active: Bool) -> (spread: Int, glyphs: [(Int, Int, Int, Int)]) {
        let w = image.width, h = image.height
        guard w > 0, h > 0,
              let c = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              c.data != nil
        else { return (0, []) }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = c.data!.assumingMemoryBound(to: UInt8.self)
        let sorted = (0..<w * h).map { Int(p[$0]) }.sorted()
        let lo = sorted[sorted.count / 2], hi = sorted[sorted.count * 985 / 1000], cut = (lo + hi) / 2
        // Boxes of the bright areas, joined over the eight neighbours.
        var label = [Bool](repeating: false, count: w * h)
        var boxes: [(Int, Int, Int, Int)] = []
        for q in 0..<w * h where Int(p[q]) > cut && !label[q] {
            var stack = [q]
            var box = (w, h, -1, -1)
            label[q] = true
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                box = (min(box.0, x), min(box.1, y), max(box.2, x), max(box.3, y))
                for dy in -1...1 {
                    for dx in -1...1 {
                        let nx = x + dx, ny = y + dy
                        if nx >= 0, ny >= 0, nx < w, ny < h, Int(p[ny * w + nx]) > cut, !label[ny * w + nx] {
                            label[ny * w + nx] = true
                            stack.append(ny * w + nx)
                        }
                    }
                }
            }
            boxes.append(box)
        }
        let heights = active ? 16...20 : 12...16
        return (hi - lo, boxes.filter { heights.contains($0.3 - $0.1 + 1) && $0.0 > 0 && $0.2 < w - 1 })
    }

    /// 1 or 11 from the ink shape: one or two thin bars of the height of a digit, with enough contrast.
    /// Vision cannot read these. Nil for any other picture.
    static func bars(in image: CGImage, active: Bool) -> Int? {
        let found = ink(in: image, active: active)
        guard found.spread >= 30, (1...2).contains(found.glyphs.count),
              found.glyphs.allSatisfy({ $0.2 - $0.0 + 1 <= 4 })
        else { return nil }
        return found.glyphs.count == 1 ? 1 : 11
    }

    /// One crop repeated side by side, black on white, stretched between its own dark and bright ends.
    static func strip(_ image: CGImage, copies: Int, gap: Int) -> CGImage? {
        let zoom = 3, margin = 60
        let w = image.width * zoom, h = image.height * zoom
        guard let a = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { return nil }
        a.interpolationQuality = .high
        a.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = a.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let sorted = (0..<w * h).map { Int(p[$0]) }.sorted()
        let hi = sorted[sorted.count * 985 / 1000], lo = sorted[sorted.count / 2]
        let from = lo + (hi - lo) * 35 / 100, to = lo + (hi - lo) * 80 / 100
        for i in 0..<w * h { p[i] = UInt8(255 - min(255, max(0, (Int(p[i]) - from) * 255 / max(1, to - from)))) }
        guard let shaded = a.makeImage(),
              let out = CGContext(
                data: nil, width: copies * (w + gap) + 2 * margin, height: h + 2 * margin, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { return nil }
        out.setFillColor(gray: 1, alpha: 1)
        out.fill(CGRect(x: 0, y: 0, width: out.width, height: out.height))
        for n in 0..<copies {
            out.draw(shaded, in: CGRect(x: margin + n * (w + gap), y: margin, width: w, height: h))
        }
        return out.makeImage()
    }

    /// The count of a row. First the bar shape. Else the digits repeated side by side, in several layouts
    /// (copies and gap). Two layouts must agree, see `TraitRules.countVote`. Without a glyph nothing is read.
    static func count(in digits: CGImage, active: Bool) throws -> Int? {
        if let n = bars(in: digits, active: active) { return n }
        guard !ink(in: digits, active: active).glyphs.isEmpty else { return nil }
        let layouts = [(5, active ? 0 : 24), (4, 30), (3, 60), (5, 60), (4, 0), (3, 0)]
        return try TraitRules.countVote(layouts: layouts.count, active: active) { i in
            guard let image = strip(digits, copies: layouts[i].0, gap: layouts[i].1) else { return nil }
            return repeated(try recognize(image, languages: ["en-US"]), copies: layouts[i].0)
        }
    }
}
