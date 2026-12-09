import CoreGraphics
import Foundation
import ImageIO
import Vision

// MARK: - Reading model

public enum ShopSlot: Equatable, Sendable {
    /// No card in the slot.
    case empty
    case name(String)
    /// A card is there but its name could not be read.
    case unread
}

/// What one screenshot shows. A nil field was not visible or not readable. Nothing is guessed.
public struct HUDReading: Equatable, Sendable {
    public var stage: String?
    public var level: Int?
    /// "6/36"
    public var xp: String?
    public var gold: Int?
    /// Five slots, only when the shop is visible.
    public var shop: [ShopSlot]?
    /// Three slots, only when "하나 선택" and the cards are visible.
    public var augmentOffer: [String?]?

    public init(
        stage: String? = nil, level: Int? = nil, xp: String? = nil, gold: Int? = nil,
        shop: [ShopSlot]? = nil, augmentOffer: [String?]? = nil
    ) {
        self.stage = stage
        self.level = level
        self.xp = xp
        self.gold = gold
        self.shop = shop
        self.augmentOffer = augmentOffer
    }
}

/// A reading with the extra data that the analyzer needs.
public struct FrameRead: Sendable {
    public var reading: HUDReading
    /// 46x25 gray thumbnails of the five shop pictures. nil when the shop is not visible.
    public var shopArt: [[UInt8]]?
    /// Vision confidence of the three offer names. Empty without an offer.
    public var offerConfidence: [Float]
    /// True when the offer cards are fading in or out. Their names are often misread then.
    public var offerFading: Bool

    public init(reading: HUDReading, shopArt: [[UInt8]]? = nil, offerConfidence: [Float] = [], offerFading: Bool = false) {
        self.reading = reading
        self.shopArt = shopArt
        self.offerConfidence = offerConfidence
        self.offerFading = offerFading
    }
}

/// Brightness rule for the offer names. Fading cards have dim text.
public enum OfferRules {
    /// The text level of a clear screenshot is 229 or more. A fading one has 217 or less.
    public static let clearTextLevel = 224

    /// The gray value at the 99.7% position of the sorted pixels: sorted[count * 997 / 1000]. 0 if empty.
    public static func textLevel(_ pixels: [UInt8]) -> Int {
        guard !pixels.isEmpty else { return 0 }
        return Int(pixels.sorted()[pixels.count * 997 / 1000])
    }

    /// True if the median of the three slot levels is below `clearTextLevel`. False if there are not three.
    public static func isFading(levels: [Int]) -> Bool {
        guard levels.count == 3 else { return false }
        return levels.sorted()[1] < clearTextLevel
    }
}

public struct FrameReadError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Reads screenshots. The analyzer uses this protocol so that tests can use a fake.
public protocol FrameReader: Sendable {
    var version: Int { get }
    /// Size class of the screenshot, without decoding it.
    func windowFit(frameAt url: URL) -> WindowFit
    func read(frameAt url: URL) throws -> FrameRead
    /// Candidate pictures of one offered card (normalized 32x32 shape vectors).
    func cardVariants(frameAt url: URL, slot: Int) -> [[Float]]?
    /// The newest owned augment icon when `count` icons are shown.
    func ownedIcon(frameAt url: URL, count: Int) -> [Float]?
    /// The lines of the trait panel. Empty if the panel is there without lines. Nil if the panel is not visible.
    func traits(frameAt url: URL) throws -> [TraitRow]?
    /// The health bars of the own units on the board and the bench. Empty if the board is there without
    /// units. Nil if the board is not visible (another player's board, or a window that was not measured).
    func units(frameAt url: URL) throws -> [UnitBar]?
}

// MARK: - Text cleanup (pure)

public enum HUDText {
    private static func isWordCharacter(_ c: Character) -> Bool {
        c == "_" || c.isLetter || c.isNumber
    }

    /// "x 3-3", "> 3-3" -> "3-3". Nil if the text is not a round name.
    public static func stage(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("x ") {
            s.removeFirst(2)
        } else {
            while let first = s.first, !isWordCharacter(first) { s.removeFirst() }
        }
        return fullMatch(s, "[0-9]-[0-9]") ? s : nil
    }

    /// "6 레벨" -> 6
    public static func level(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasSuffix("레벨") else { return nil }
        var digits = String(s.dropLast(2))
        if digits.hasSuffix(" ") { digits.removeLast() }
        guard (1...2).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(digits), (1...11).contains(value)
        else { return nil }
        return value
    }

    /// "6/36". A bar read as `|` counts as a 1.
    public static func xp(_ raw: String) -> String? {
        let s = raw.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "|", with: "1")
        return fullMatch(s, "[0-9]+/[0-9]+") ? s : nil
    }

    /// Two or three digits, without a leading zero.
    public static func gold(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return fullMatch(s, "[1-9][0-9]{1,2}") ? Int(s) : nil
    }

    /// Name read from a shop card: without the marks at both ends. A `•` inside becomes a space.
    public static func shopName(_ raw: String) -> String {
        var chars = Array(raw.replacingOccurrences(of: "•", with: " "))
        func keep(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        while let first = chars.first, !keep(first) { chars.removeFirst() }
        while let last = chars.last, !keep(last) { chars.removeLast() }
        return String(chars).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    /// Number of single-character edits between two strings (not jamo).
    public static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var prev = row[0]
            row[0] = i
            for j in 1...y.count {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (x[i - 1] == y[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return row[y.count]
    }

    /// True if "하나 선택" is in the text.
    public static func hasPickPrompt(_ raw: String) -> Bool {
        raw.replacingOccurrences(of: " ", with: "").contains("하나선택")
    }

    private static func fullMatch(_ s: String, _ pattern: String) -> Bool {
        s.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }
}

// MARK: - Gold rules (pure)

public enum GoldRules {
    /// True if the ink range is that of one digit: it starts right of 19 percent and ends left of
    /// 50 percent of the width. False without ink.
    public static func isLoneDigit(inkFrom lo: Int, to hi: Int, width: Int) -> Bool {
        guard width > 0, lo >= 0, hi >= lo else { return false }
        return Double(lo) / Double(width) >= 0.19 && Double(hi) / Double(width) <= 0.50
    }

    /// The value when the text is the same number `copies` times. Spaces are ignored, and O, o, I, l
    /// and | count as digits. The number needs a digit count from `digits`. A number of two or more
    /// digits must not start with 0.
    public static func repeated(_ raw: String, copies: Int, digits: ClosedRange<Int>) -> Int? {
        let text = raw.filter { !$0.isWhitespace }.map { c -> Character in
            switch c {
            case "O", "o": return "0"
            case "I", "l", "|": return "1"
            default: return c
            }
        }
        guard copies > 0, !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        for d in digits where d > 0 && text.count == copies * d {
            let unit = text.prefix(d)
            guard (0..<copies).allSatisfy({ text.dropFirst($0 * d).prefix(d).elementsEqual(unit) }) else { return nil }
            if d > 1, unit.first == "0" { return nil }
            return Int(String(unit))
        }
        return nil
    }
}

// MARK: - Shop rules (pure)

public enum ShopRules {
    /// A card picture with a brightness spread below this is an empty slot.
    public static let emptyArtDeviation = 25.0
    /// Pictures with a mean absolute difference up to this are the same card.
    public static let sameArtDifference = 6.0

    public static func deviation(_ pixels: [UInt8]) -> Double {
        guard !pixels.isEmpty else { return 0 }
        let n = Double(pixels.count)
        let mean = pixels.reduce(0.0) { $0 + Double($1) } / n
        let variance = pixels.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / n
        return variance.squareRoot()
    }

    /// The shop is visible when the level text is there and the pictures are not a flat fade.
    public static func isVisible(levelTextSeen: Bool, deviations: [Double]) -> Bool {
        guard levelTextSeen, let first = deviations.first else { return false }
        if deviations.allSatisfy({ $0 < 4 }) { return false }
        if deviations.allSatisfy({ abs($0 - first) < 4 }) { return false }
        return true
    }

    public static func meanDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var sum = 0
        for i in a.indices { sum += abs(Int(a[i]) - Int(b[i])) }
        return Double(sum) / Double(a.count)
    }

    /// Builds the slots from the names read and the picture spreads.
    public static func slots(names: [String], deviations: [Double]) -> [ShopSlot] {
        (0..<5).map { i in
            if deviations[i] < emptyArtDeviation { return .empty }
            return names[i].isEmpty ? .unread : .name(names[i])
        }
    }

    /// True if at least one slot has a name.
    public static func hasName(_ slots: [ShopSlot]) -> Bool {
        slots.contains { if case .name = $0 { return true } else { return false } }
    }

    /// Any letter or digit in the middle of the panel, whatever it says.
    public static func panelCoversShop(text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    /// The name when the text says it `copies` times: "애니 애니 애니 애니" -> "애니", "멜멜멜멜" -> "멜",
    /// a name of two words four times -> that name. Nil otherwise.
    public static func repeatedName(_ raw: String, copies: Int = 4) -> String? {
        let words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard copies > 0, !words.isEmpty else { return nil }
        if words.count % copies == 0 {
            let size = words.count / copies
            let first = Array(words[0..<size])
            if (1..<copies).allSatisfy({ Array(words[$0 * size..<($0 + 1) * size]) == first }) {
                return first.joined(separator: " ")
            }
        }
        let joined = words.joined()
        guard joined.count % copies == 0 else { return nil }
        let unit = String(joined.prefix(joined.count / copies))
        return joined == String(repeating: unit, count: copies) ? unit : nil
    }

    /// Names this close (in characters) with the same picture are the same card.
    public static func sameName(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        return min(a.count, b.count) >= 4 && HUDText.editDistance(a, b) <= 1
    }

    /// An unread card keeps the name of the same card in the previous screenshot.
    /// A name that differs by one character from the previous name of the same picture is the
    /// previous name: the reader jittered, the card did not change.
    public static func inherit(
        _ slots: [ShopSlot], art: [[UInt8]], previousSlots: [ShopSlot]?, previousArt: [[UInt8]]?
    ) -> [ShopSlot] {
        guard let previousSlots, let previousArt, previousSlots.count == 5, previousArt.count == 5,
              slots.count == 5, art.count == 5
        else { return slots }
        return (0..<5).map { i in
            guard case .name(let before) = previousSlots[i],
                  meanDifference(art[i], previousArt[i]) <= sameArtDifference
            else { return slots[i] }
            switch slots[i] {
            case .unread: return previousSlots[i]
            case .name(let now) where sameName(now, before): return previousSlots[i]
            default: return slots[i]
            }
        }
    }
}

// MARK: - Image helpers

enum ImageTools {
    static let background = CGColor(red: 0.06, green: 0.11, blue: 0.13, alpha: 1)

    static func canvas(_ w: Int, _ h: Int) -> CGContext {
        let c = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        return c
    }

    /// Decodes a file into a plain bitmap, so that crops are cheap.
    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        let c = canvas(image.width, image.height)
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return c.makeImage()
    }

    static func size(of url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (w, h)
    }

    static func crop(_ image: CGImage, _ probe: CGRect) -> CGImage? {
        let r = HUDLayout.rect(probe, width: image.width, height: image.height).integral
        return image.cropping(to: r)
    }

    /// Gray thumbnail of a crop.
    static func gray(_ image: CGImage, width: Int, height: Int, quality: CGInterpolationQuality) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height)
        bytes.withUnsafeMutableBytes { buffer in
            guard let c = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            else { return }
            c.interpolationQuality = quality
            c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    /// Leftmost and rightmost column with a blue channel of 160 or more. Coins are not blue enough.
    static func blueInk(_ image: CGImage) -> (lo: Int, hi: Int)? {
        let c = canvas(image.width, image.height)
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var lo = Int.max, hi = -1
        for x in 0..<image.width {
            for y in 0..<image.height where p[y * c.bytesPerRow + x * 4 + 2] >= 160 {
                lo = min(lo, x)
                hi = max(hi, x)
            }
        }
        return hi < 0 ? nil : (lo, hi)
    }

    /// `copies` crops side by side, each enlarged three times, on the plain background. Then every
    /// pixel becomes black on white by `shade` (red, green and blue in, one gray value out).
    static func strip(_ image: CGImage, copies: Int, shade: (Int, Int, Int) -> Int) -> CGImage? {
        let k = 3, margin = 60
        let w = image.width * k, h = image.height * k
        let c = canvas(copies * w + 2 * margin, h + 2 * margin)
        c.setFillColor(background)
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        for n in 0..<copies { c.draw(image, in: CGRect(x: margin + n * w, y: margin, width: w, height: h)) }
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for y in 0..<c.height {
            for x in 0..<c.width {
                let q = p + y * c.bytesPerRow + x * 4
                let v = UInt8(min(255, max(0, shade(Int(q[0]), Int(q[1]), Int(q[2])))))
                q[0] = v
                q[1] = v
                q[2] = v
            }
        }
        return c.makeImage()
    }

    /// A name line enlarged three times in gray, black on white, cut 18 px right of the last ink
    /// column, and repeated `copies` times on white. Nil without ink.
    static func nameStrip(_ image: CGImage, copies: Int) -> CGImage? {
        let k = 3, margin = 60
        let w = image.width * k, h = image.height * k
        guard let c = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { return nil }
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = c.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for i in 0..<w * h { p[i] = UInt8(255 - min(255, max(0, (Int(p[i]) - 130) * 255 / 80))) }
        var lastInk: Int?
        for x in 0..<w {
            var dark = 0
            for y in 0..<h where p[y * w + x] < 100 { dark += 1 }
            if dark >= 2 * k { lastInk = x }
        }
        guard let lastInk else { return nil }
        let right = min(w, lastInk + 6 * k)
        guard let line = c.makeImage()?.cropping(to: CGRect(x: 0, y: 0, width: right, height: h)),
              let out = CGContext(
                data: nil, width: copies * right + 2 * margin, height: h + 2 * margin, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { return nil }
        out.setFillColor(gray: 1, alpha: 1)
        out.fill(CGRect(x: 0, y: 0, width: out.width, height: out.height))
        for n in 0..<copies { out.draw(line, in: CGRect(x: margin + n * right, y: margin, width: right, height: h)) }
        return out.makeImage()
    }

    /// Normalized shape vector of a crop (brightness minus mean, unit length).
    static func shapeVector(_ image: CGImage, side n: Int = 32) -> [Float] {
        let b = gray(image, width: n, height: n, quality: .high)
        let mean = b.reduce(0.0) { $0 + Double($1) } / Double(n * n)
        let d = b.map { Double($0) - mean }
        let norm = max(d.reduce(0) { $0 + $1 * $1 }.squareRoot(), 1e-9)
        return d.map { Float($0 / norm) }
    }
}

// MARK: - Reader

/// Reads the HUD with Vision. Needs no state, so one instance can serve many threads.
public final class HUDReader: FrameReader {
    public static let readerVersion = 3
    public var version: Int { HUDReader.readerVersion }

    public init() {}

    public func windowFit(frameAt url: URL) -> WindowFit {
        guard let size = ImageTools.size(of: url) else { return .unsupported }
        return HUDLayout.fit(width: size.width, height: size.height)
    }

    public func read(frameAt url: URL) throws -> FrameRead {
        guard let image = ImageTools.load(url) else { throw FrameReadError("화면을 열 수 없습니다") }
        if HUDLayout.fit(width: image.width, height: image.height) == .unsupported {
            throw FrameReadError("지원하지 않는 창 크기입니다")
        }
        return try read(image)
    }

    /// Reads a decoded screenshot.
    func read(_ image: CGImage) throws -> FrameRead {
        var reading = HUDReading()
        var levelText = ""
        if let c = ImageTools.crop(image, HUDLayout.level) {
            levelText = try Self.text(c, languages: ["ko-KR", "en-US"]).text
        }
        reading.level = HUDText.level(levelText)
        if let c = ImageTools.crop(image, HUDLayout.stage) {
            reading.stage = HUDText.stage(try Self.text(c, languages: ["en-US"]).text)
        }
        if let c = ImageTools.crop(image, HUDLayout.xp) {
            reading.xp = HUDText.xp(try Self.text(c, languages: ["en-US"]).text)
        }
        let levelTextSeen = levelText.contains("레벨")
        if let c = ImageTools.crop(image, HUDLayout.gold) {
            if levelTextSeen, let ink = ImageTools.blueInk(c),
               GoldRules.isLoneDigit(inkFrom: ink.lo, to: ink.hi, width: c.width)
            {
                reading.gold = try loneGoldDigit(image)
            } else {
                reading.gold = HUDText.gold(try Self.text(c, languages: ["en-US"]).text)
                if reading.gold == nil, levelTextSeen { reading.gold = try wideGold(c) }
            }
        }

        // Shop: the pictures decide whether a slot is empty, Vision reads the names of the others.
        var art: [[UInt8]] = []
        for r in HUDLayout.shopArt {
            if let c = ImageTools.crop(image, r) {
                art.append(ImageTools.gray(c, width: 46, height: 25, quality: .medium))
            } else {
                art.append([UInt8](repeating: 0, count: 46 * 25))
            }
        }
        let deviations = art.map(ShopRules.deviation)
        var shopArt: [[UInt8]]?
        if ShopRules.isVisible(levelTextSeen: levelTextSeen, deviations: deviations) {
            var names = try shopNames(image)
            var slots = ShopRules.slots(names: names, deviations: deviations)
            // A shop without any name may be covered by a panel (sale, item, ...). Text in the middle of
            // the panel then means that the shop is not visible. A shop that was bought out has no text.
            var saleShown = false
            if !ShopRules.hasName(slots), let c = ImageTools.crop(image, HUDLayout.salePanel) {
                saleShown = ShopRules.panelCoversShop(text: try Self.text(c, languages: ["ko-KR", "en-US"]).text)
            }
            if !saleShown {
                // Short names are lost in the one-line read. Read each card with a name line again.
                for i in 0..<5 where deviations[i] >= ShopRules.emptyArtDeviation && names[i].isEmpty {
                    names[i] = try repeatedShopName(image, slot: i)
                }
                slots = ShopRules.slots(names: names, deviations: deviations)
                reading.shop = slots
                shopArt = art
            }
        }

        // Augment offer: only with the prompt and at least two card names.
        var confidence: [Float] = []
        var fading = false
        if let c = ImageTools.crop(image, HUDLayout.offerPick),
           HUDText.hasPickPrompt(try Self.text(c, languages: ["ko-KR", "en-US"]).text)
        {
            var names: [String?] = []
            var levels: [Int] = []
            for r in HUDLayout.offerNames {
                if let card = ImageTools.crop(image, r) {
                    levels.append(OfferRules.textLevel(
                        ImageTools.gray(card, width: card.width, height: card.height, quality: .none)))
                    let t = try Self.text(card, languages: ["ko-KR", "en-US"])
                    let name = t.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    names.append(name.isEmpty ? nil : name)
                    confidence.append(t.confidence)
                } else {
                    names.append(nil)
                    confidence.append(0)
                }
            }
            if names.compactMap({ $0 }).count >= 2 {
                reading.augmentOffer = names
                fading = OfferRules.isFading(levels: levels)
            } else {
                confidence = []
            }
        }
        return FrameRead(reading: reading, shopArt: shopArt, offerConfidence: confidence, offerFading: fading)
    }

    // MARK: Vision

    /// Text of a crop, left to right, with the lowest confidence. The crop is enlarged three times
    /// and put on a plain background, which Vision reads better than the bare crop.
    static func text(_ image: CGImage, languages: [String]) throws -> (text: String, confidence: Float) {
        let k = 3, p = 60
        let c = ImageTools.canvas(image.width * k + 2 * p, image.height * k + 2 * p)
        c.setFillColor(ImageTools.background)
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.draw(image, in: CGRect(x: p, y: p, width: image.width * k, height: image.height * k))
        guard let padded = c.makeImage() else { throw FrameReadError("그림을 만들 수 없습니다") }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: padded).perform([request])
        let found = (request.results ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            .compactMap { $0.topCandidates(1).first }
        return (found.map(\.string).joined(separator: " "), found.map(\.confidence).min() ?? 0)
    }

    /// Text lines of a strip, left to right.
    private func lines(_ strip: CGImage, languages: [String]) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: strip).perform([request])
        return (request.results ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            .compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    /// A lone digit is too little text for Vision. Repeat it five times and need all five to agree.
    func loneGoldDigit(_ image: CGImage) throws -> Int? {
        guard let g = ImageTools.crop(image, HUDLayout.loneGoldDigit),
              let strip = ImageTools.strip(g, copies: 5, shade: { r, gr, b in 255 - ((r + gr + b) / 3 - 60) * 255 / 140 })
        else { return nil }
        return GoldRules.repeated(try lines(strip, languages: ["en-US"]), copies: 5, digits: 1...1)
    }

    /// The whole gold region repeated three times, for a number that the first read missed.
    func wideGold(_ g: CGImage) throws -> Int? {
        guard let strip = ImageTools.strip(g, copies: 3, shade: { _, _, b in 255 - (b - 120) * 255 / 80 })
        else { return nil }
        return GoldRules.repeated(try lines(strip, languages: ["en-US"]), copies: 3, digits: 2...3)
    }

    /// One shop name read alone: the name line repeated four times. Needs the same name four times.
    func repeatedShopName(_ image: CGImage, slot: Int) throws -> String {
        guard let g = ImageTools.crop(image, HUDLayout.shopNames[slot]), let strip = ImageTools.nameStrip(g, copies: 4)
        else { return "" }
        let text = try lines(strip, languages: ["ko-KR"])
        return ShopRules.repeatedName(text).map(HUDText.shopName) ?? ""
    }

    /// The five shop names from one request: the name lines side by side, each word put in a slot
    /// by its position.
    func shopNames(_ image: CGImage) throws -> [String] {
        let slotWidth = 480, pad = 40
        let width = 5 * slotWidth + 80
        guard let c = CGContext(
            data: nil, width: width, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { return Array(repeating: "", count: 5) }
        c.interpolationQuality = .high
        c.setFillColor(gray: 0.12, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: width, height: 200))
        for (n, r) in HUDLayout.shopNames.enumerated() {
            if let g = ImageTools.crop(image, r) {
                c.draw(g, in: CGRect(x: pad + n * slotWidth, y: 50, width: 472, height: 100))
            }
        }
        guard let strip = c.makeImage() else { return Array(repeating: "", count: 5) }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ko-KR"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: strip).perform([request])
        var out = [String](repeating: "", count: 5)
        for observation in (request.results ?? []).sorted(by: { $0.boundingBox.minX < $1.boundingBox.minX }) {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let string = candidate.string
            var index = string.startIndex
            while index < string.endIndex {
                if string[index] == " " {
                    index = string.index(after: index)
                    continue
                }
                var end = index
                while end < string.endIndex, string[end] != " " { end = string.index(after: end) }
                let word = string[index..<end]
                let box = (try? candidate.boundingBox(for: index..<end))?.boundingBox ?? observation.boundingBox
                let slot = min(4, max(0, Int((box.midX * Double(width) - Double(pad)) / Double(slotWidth))))
                out[slot] += (out[slot].isEmpty ? "" : " ") + word
                index = end
            }
        }
        return out.map(HUDText.shopName)
    }

    public func traits(frameAt url: URL) throws -> [TraitRow]? {
        try TraitReader.read(frameAt: url)
    }

    public func units(frameAt url: URL) throws -> [UnitBar]? {
        try BoardReader.read(frameAt: url)
    }

    // MARK: Augment pictures

    public func cardVariants(frameAt url: URL, slot: Int) -> [[Float]]? {
        guard (0..<3).contains(slot), let image = ImageTools.load(url) else { return nil }
        var out: [[Float]] = []
        for window in HUDLayout.offerIconWindows(slot: slot) {
            if let c = ImageTools.crop(image, window) { out.append(ImageTools.shapeVector(c)) }
        }
        return out.isEmpty ? nil : out
    }

    public func ownedIcon(frameAt url: URL, count: Int) -> [Float]? {
        guard count >= 1, let image = ImageTools.load(url),
              let c = ImageTools.crop(image, HUDLayout.ownedIcon(count: count))
        else { return nil }
        return ImageTools.shapeVector(c)
    }
}
