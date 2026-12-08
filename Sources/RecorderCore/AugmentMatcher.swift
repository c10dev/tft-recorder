import Foundation

/// Finds which offered augment the player took: compares the newest owned icon with the pictures
/// of the offered cards. The rules are pure so that tests can check the thresholds.
public enum AugmentMatcher {
    /// The best correlation must reach this.
    public static let minimumScore = 0.70
    /// The best name must beat the best other name by this much.
    public static let minimumMargin = 0.15
    /// Screenshots used per pick.
    public static let maxAfterFrames = 5

    public struct FrameDecision: Equatable, Sendable {
        public var name: String?
        /// Score of the best name.
        public var score: Double
        public var runnerUp: Double?

        /// The best name reaches the minimum but too close to the second one.
        public var isAmbiguous: Bool { name == nil && score >= AugmentMatcher.minimumScore }
    }

    public enum Verdict: Equatable, Sendable {
        case auto(name: String, score: Double)
        case unknown
    }

    /// Correlation of two normalized vectors.
    public static func dot(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count else { return -1 }
        var sum: Float = 0
        for i in a.indices { sum += a[i] * b[i] }
        return Double(sum)
    }

    /// Best correlation of an icon with the search pictures of one card.
    public static func bestScore(icon: [Float], variants: [[Float]]) -> Double {
        variants.reduce(-1.0) { max($0, dot(icon, $1)) }
    }

    /// Decision of one screenshot. `scores` has one value per distinct card name.
    public static func decide(scores: [String: Double]) -> FrameDecision {
        let ranked = scores.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        guard let best = ranked.first else { return FrameDecision(name: nil, score: 0, runnerUp: nil) }
        let second = ranked.dropFirst().first?.value
        let clear = best.value >= minimumScore && (second.map { best.value - $0 >= minimumMargin } ?? true)
        return FrameDecision(name: clear ? best.key : nil, score: best.value, runnerUp: second)
    }

    /// Indexes of up to `limit` screenshots, spread over `count` screenshots in time order.
    /// The first screenshots after a pick may still show the icon fly in, so the spread reaches far.
    public static func spread(count: Int, limit: Int = maxAfterFrames) -> [Int] {
        guard count > 0, limit > 0 else { return [] }
        if count <= limit { return Array(0..<count) }
        if limit == 1 { return [count - 1] }
        return (0..<limit).map { Int((Double($0) * Double(count - 1) / Double(limit - 1)).rounded()) }
    }

    /// Joins the decisions of several screenshots.
    /// - A screenshot where two names are too close is a conflict: unknown.
    /// - A screenshot where no name reaches the minimum shows no icon yet (or the wrong one) and counts
    ///   as no evidence.
    /// - More than half of the screenshots must name the same card. Two different names are unknown.
    public static func combine(_ frames: [FrameDecision]) -> Verdict {
        guard !frames.isEmpty else { return .unknown }
        if frames.contains(where: { $0.isAmbiguous }) { return .unknown }
        let clear = frames.filter { $0.name != nil }
        guard let name = clear.first?.name, clear.allSatisfy({ $0.name == name }), clear.count * 2 > frames.count
        else { return .unknown }
        let mean = clear.reduce(0.0) { $0 + $1.score } / Double(clear.count)
        return .auto(name: name, score: mean)
    }
}
