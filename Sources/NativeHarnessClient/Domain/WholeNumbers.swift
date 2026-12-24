import Foundation

extension FixedWidthInteger {
    init(saturating value: Double) {
        let whole = value.rounded(.towardZero)
        self = Self(exactly: whole) ?? (whole > 0 ? .max : whole < 0 ? .min : 0)
    }
}

extension JSONValue {
    var unsignedCount: UInt64? {
        doubleValue.flatMap { $0 >= 0 ? UInt64(exactly: $0.rounded(.towardZero)) : nil }
    }
}
