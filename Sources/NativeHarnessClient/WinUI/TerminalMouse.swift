import Foundation

enum TerminalMouse {
    static func released(_ button: Int, in report: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        let start = Array("\u{1B}[<".utf8)
        guard button > 0, report.starts(with: start), report.last == UInt8(ascii: "m"),
              let end = report.firstIndex(of: UInt8(ascii: ";")),
              let flags = Int(String(decoding: report[(report.startIndex + start.count)..<end], as: UTF8.self)) else { return report }
        return (start + Array("\(flags & ~3 | button)".utf8) + report[end...])[...]
    }
}

struct TerminalWheel {
    private static let pause = Duration.seconds(1)

    private var rest = 0.0
    private var turnedAt: ContinuousClock.Instant?

    mutating func steps(turning delta: Double, perNotch: Double, at time: ContinuousClock.Instant = .now) -> Int {
        if rest * delta < 0 || turnedAt.map({ time - $0 > Self.pause }) == true { rest = 0 }
        turnedAt = time
        rest += delta / 120
        let steps = rest * perNotch
        let whole = Int((steps + (steps < 0 ? -0.001 : 0.001)).rounded(.towardZero))
        rest -= Double(whole) / perNotch
        return whole
    }
}
