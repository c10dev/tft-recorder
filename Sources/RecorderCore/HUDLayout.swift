import CoreGraphics
import Foundation

/// How a captured window size relates to the sizes that were measured.
public enum WindowFit: Equatable, Sendable {
    /// 2560x1504. The accuracy of the reader was measured at this size.
    case verified
    /// Other size with a plausible title bar. The reader runs, but its accuracy is unknown.
    case supported
    /// The window does not look like a 16:9 game area with a title bar.
    case unsupported
}

/// Positions of the HUD parts. Pure functions.
///
/// The constants are in the coordinate space of the first probe: 2520 units wide for a
/// 2560x1504 window (title bar of 64 px included). `rect(_:width:height:)` turns them into
/// pixels of any window with a 16:9 game area below a title bar.
public enum HUDLayout {
    public static let referenceWidth = 2560
    public static let referenceHeight = 1504
    /// Width of the probe coordinate space.
    static let probeWidth = 2520.0
    /// Largest share of the window height that the title bar may take.
    public static let maxTitleBarShare = 0.06

    public static func titleBarHeight(width: Int, height: Int) -> Double {
        Double(height) - Double(width) * 9.0 / 16.0
    }

    public static func fit(width: Int, height: Int) -> WindowFit {
        guard width > 0, height > 0 else { return .unsupported }
        if width == referenceWidth && height == referenceHeight { return .verified }
        let bar = titleBarHeight(width: width, height: height)
        if bar >= 0 && bar <= Double(height) * maxTitleBarShare { return .supported }
        return .unsupported
    }

    /// Pixel rectangle of a probe-space rectangle.
    /// x and sizes scale with the width. y is measured in the game area, below the title bar.
    public static func rect(_ probe: CGRect, width: Int, height: Int) -> CGRect {
        let u = Double(width) / probeWidth
        let bar = titleBarHeight(width: width, height: height)
        // Probe y includes the 64 px title bar of the reference window, scaled by 2560/2520.
        let referenceBar = 64.0
        let gameY = probe.minY * 2560.0 / probeWidth - referenceBar
        let scale = Double(width) / 2560.0
        return CGRect(
            x: probe.minX * u, y: bar + gameY * scale, width: probe.width * u, height: probe.height * u)
    }

    // MARK: Regions (probe space)

    public static let stage = CGRect(x: 1004, y: 68, width: 68, height: 38)
    public static let level = CGRect(x: 446, y: 1218, width: 130, height: 42)
    public static let xp = CGRect(x: 590, y: 1220, width: 90, height: 38)
    public static let gold = CGRect(x: 1330, y: 1220, width: 66, height: 44)
    /// A single gold digit is read from this narrow part of the gold region.
    public static let loneGoldDigit = CGRect(x: 1342, y: 1220, width: 30, height: 44)

    /// Text in the middle of the shop panel. While a unit is dragged for sale it says "판매".
    public static let salePanel = CGRect(x: 1040, y: 1340, width: 410, height: 70)

    public static let offerPick = CGRect(x: 1130, y: 290, width: 260, height: 70)
    public static let offerNames = [
        CGRect(x: 520, y: 748, width: 350, height: 60),
        CGRect(x: 1085, y: 748, width: 350, height: 60),
        CGRect(x: 1648, y: 748, width: 350, height: 60),
    ]

    /// Left edges of the five shop cards.
    static let shopLeft: [Double] = [720, 985, 1250, 1515, 1780]
    /// Name line of a shop card, for the one-request strip read.
    public static let shopNames: [CGRect] = shopLeft.map { CGRect(x: $0 + 4, y: 1434, width: 170, height: 36) }
    /// Picture of a shop card.
    public static let shopArt: [CGRect] = shopLeft.map { CGRect(x: $0 + 10, y: 1292, width: 230, height: 125) }

    /// Centers of the three augment cards.
    static let offerCenterX: [Double] = [693, 1257, 1822]
    static let offerCenterY = 620.0

    /// Search window of the icon of an offered card: size, x shift and y shift in probe units.
    public static func offerIconWindows(slot: Int) -> [CGRect] {
        var out: [CGRect] = []
        for s in stride(from: 170.0, through: 230, by: 10) {
            for dx in stride(from: -12.0, through: 12, by: 6) {
                for dy in stride(from: -18.0, through: 18, by: 6) {
                    out.append(CGRect(
                        x: offerCenterX[slot] - s / 2 + dx, y: offerCenterY - s / 2 + dy, width: s, height: s))
                }
            }
        }
        return out
    }

    /// The newest owned augment icon when `count` icons are shown.
    public static func ownedIcon(count n: Int) -> CGRect {
        let x = 670.5 - 25 * Double(n) + 50 * Double(n - 1)
        return CGRect(x: x + 1, y: 365, width: 48, height: 48)
    }
}
