import Foundation

public struct UsageLimitRemaining: Equatable, Sendable {
    public static let lowPercent = 20

    public let fraction: Double

    public init(fraction: Double) {
        self.fraction = fraction.isFinite ? min(max(fraction, 0), 1) : 0
    }

    public init(usedFraction: Double) {
        self.init(fraction: 1 - usedFraction)
    }

    public init(remainingPercent: Double) {
        self.init(fraction: remainingPercent / 100)
    }

    public init(usedPercent: Double) {
        self.init(fraction: 1 - usedPercent / 100)
    }

    public var percent: Int { Int(((fraction * 100 * 1_000_000).rounded() / 1_000_000).rounded()) }

    public var isUnderOnePercent: Bool { fraction > 0 && percent == 0 }

    public var isLow: Bool { percent <= Self.lowPercent }

    public var amount: String { isUnderOnePercent ? "< 1%" : "\(percent)%" }
}
