import Foundation

struct RemotePageLight: Equatable, Sendable {
    enum Sight { case small, same, other }

    let values: [Float]
    let width: Int
    let height: Int

    init?(values: [Float], width: Int, height: Int) {
        guard width > 0, height > 0, values.count == width * height else { return nil }
        self.values = values
        self.width = width
        self.height = height
    }

    init?(_ pixels: WindowsPixels) {
        guard pixels.bytes.count == pixels.width * pixels.height * 4 else { return nil }
        let values = stride(from: 0, to: pixels.bytes.count, by: 4).map { index -> Float in
            let blue = Float(pixels.bytes[index]), green = Float(pixels.bytes[index + 1]), red = Float(pixels.bytes[index + 2])
            return 0.114 * blue + 0.587 * green + 0.299 * red
        }
        self.init(values: values, width: pixels.width, height: pixels.height)
    }

    @concurrent nonisolated static func read(_ picture: Data) async -> RemotePageLight? {
        guard let pixels = try? await WindowsPixels.upright(picture, longestSide: 128) else { return nil }
        return RemotePageLight(pixels)
    }

    var isFlat: Bool {
        let count = Float(values.count), mean = values.reduce(0, +) / count
        return !Self.isVaried(values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }, count)
    }

    private static func isVaried(_ spread: Float, _ count: Float) -> Bool { spread > count * 9 }

    func sight(after page: RemotePageLight, apart most: Int = 2) -> Sight {
        let columns = min(width, page.width), rows = min(height, page.height)
        guard max(width, page.width) - columns <= most, max(height, page.height) - rows <= most, columns >= 16, rows >= 16
        else { return .other }
        return cut(to: columns, rows).compared(with: page.cut(to: columns, rows))
    }

    private func cut(to columns: Int, _ rows: Int) -> RemotePageLight {
        guard columns != width || rows != height else { return self }
        let kept = (0..<rows).flatMap { values[($0 * width)..<($0 * width + columns)] }
        return RemotePageLight(values: kept, width: columns, height: rows) ?? self
    }

    private func compared(with whole: RemotePageLight) -> Sight {
        let unchanged = Self.likeness(values, whole.values)
        guard unchanged < 0.8 else { return unchanged >= 0.995 ? .same : .other }
        func alike(_ percent: Float) -> Float {
            let scale = percent / 100, columns = Int((Float(width) * scale).rounded()), rows = Int((Float(height) * scale).rounded())
            let corner = (0..<rows).flatMap { values[($0 * width)..<($0 * width + columns)] }
            return Self.likeness(corner, whole.shrunk(to: scale, columns: columns, rows: rows))
        }
        var closest = (percent: Float(0), alike: Float(0))
        for percent in stride(from: Float(30), through: 80, by: 1) {
            let found = alike(percent)
            if found > closest.alike { closest = (percent, found) }
        }
        guard closest.alike >= 0.7 else { return .other }
        let best = max(closest.alike, alike(closest.percent - 0.5), alike(closest.percent + 0.5))
        return best >= 0.85 && best - unchanged >= 0.2 ? .small : .other
    }

    private func shrunk(to scale: Float, columns: Int, rows: Int) -> [Float] {
        let across = Self.spans(columns, of: width, scale: scale), down = Self.spans(rows, of: height, scale: scale)
        var narrow: [Float] = []
        narrow.reserveCapacity(height * columns)
        for start in stride(from: 0, to: values.count, by: width) {
            for column in across { narrow.append(column.reduce(0) { $0 + $1.part * values[start + $1.index] }) }
        }
        var small: [Float] = []
        small.reserveCapacity(rows * columns)
        for row in down {
            for column in 0..<columns { small.append(row.reduce(0) { $0 + $1.part * narrow[$1.index * columns + column] }) }
        }
        return small
    }

    private static func spans(_ count: Int, of limit: Int, scale: Float) -> [[(index: Int, part: Float)]] {
        (0..<count).map { place in
            let start = Float(place) / scale, end = min(Float(place + 1) / scale, Float(limit))
            let first = min(Int(start), limit - 1), last = min(max(Int(end.rounded(.up)), first + 1), limit)
            let parts = (first..<last).map { (index: $0, part: max(min(Float($0 + 1), end) - max(Float($0), start), 0)) }
            let whole = parts.reduce(0) { $0 + $1.part }
            return whole > 0 ? parts.map { ($0.index, $0.part / whole) } : parts
        }
    }

    private static func likeness(_ one: [Float], _ other: [Float]) -> Float {
        guard one.count == other.count, !one.isEmpty else { return 0 }
        let count = Float(one.count), mean = one.reduce(0, +) / count, otherMean = other.reduce(0, +) / count
        var spread: Float = 0, otherSpread: Float = 0, shared: Float = 0
        for (value, otherValue) in zip(one, other) {
            let step = value - mean, otherStep = otherValue - otherMean
            spread += step * step
            otherSpread += otherStep * otherStep
            shared += step * otherStep
        }
        guard isVaried(spread, count), isVaried(otherSpread, count) else { return 0 }
        return shared / (spread * otherSpread).squareRoot()
    }
}

@MainActor
final class RemoteShrunkPages {
    enum Verdict { case draw, hold, ask }

    static let patience: Duration = .milliseconds(600)
    static let limit: Duration = .milliseconds(2_400)

    private var whole: (frame: RemoteBrowserModel.Frame, light: RemotePageLight?)?
    private var read: (number: Int, light: RemotePageLight?)?
    private var heldSince: ContinuousClock.Instant?
    private var hasAsked = false

    nonisolated static func isExpected(from version: String?) -> Bool {
        let known = (version ?? "").split(separator: ".", omittingEmptySubsequences: false).map { part in
            Int(part.prefix { $0.isASCII && $0.isNumber })
        }
        guard known.count >= 3, let major = known[0], let minor = known[1], let patch = known[2] else { return true }
        return (major, minor, patch) <= (0, 11, 37)
    }

    var hasPage: Bool { whole != nil }

    func shown(_ frame: RemoteBrowserModel.Frame) {
        whole = (frame, read?.number == frame.number ? read?.light : nil)
        read = nil
        settle()
    }

    func forget() {
        whole = nil
        read = nil
        settle()
    }

    func settle() {
        heldSince = nil
        hasAsked = false
    }

    func rest(now: ContinuousClock.Instant = .now) -> Duration {
        guard let heldSince else { return .zero }
        let waited = now - heldSince
        return max((waited < Self.patience ? Self.patience : Self.limit) - waited, .zero)
    }

    func verdict(on frame: RemoteBrowserModel.Frame, now: () -> ContinuousClock.Instant = { .now }) async -> Verdict {
        guard let page = whole, Self.areAlikeInSize(page.frame, frame) else { return .draw }
        var known = page.light
        if known == nil { known = await RemotePageLight.read(page.frame.image) }
        let light = await RemotePageLight.read(frame.image)
        guard whole?.frame == page.frame else { return .draw }
        whole?.light = known
        read = (frame.number, light)
        guard let known, let light else {
            settle()
            return .draw
        }
        let waited = heldSince.map { now() - $0 }
        if light.isFlat, !known.isFlat, page.frame.tabID == frame.tabID, waited.map({ $0 < Self.patience }) ?? true {
            if heldSince == nil { heldSince = now() }
            return .hold
        }
        let sight = await Self.sight(of: light, after: known, apart: Self.lacksBar(page.frame, frame) ? 8 : 2)
        switch sight {
        case .small:
            guard let waited else {
                heldSince = now()
                return .hold
            }
            guard waited >= Self.patience else { return .hold }
            guard hasAsked else {
                hasAsked = true
                return .ask
            }
            return waited < Self.limit ? .hold : .draw
        case .same where waited.map { $0 < Self.patience } == true:
            return .hold
        case .same, .other:
            settle()
            return .draw
        }
    }

    private static func areAlikeInSize(_ one: RemoteBrowserModel.Frame, _ other: RemoteBrowserModel.Frame) -> Bool {
        let scrollBar = 20.0, pixels = 4 + scrollBar * Double(one.width) / max(one.viewportWidth, 1)
        return abs(one.viewportWidth - other.viewportWidth) <= scrollBar && abs(one.viewportHeight - other.viewportHeight) <= scrollBar
            && Double(abs(one.width - other.width)) <= pixels && Double(abs(one.height - other.height)) <= pixels
    }

    private static func lacksBar(_ one: RemoteBrowserModel.Frame, _ other: RemoteBrowserModel.Frame) -> Bool {
        abs(one.viewportWidth - other.viewportWidth) > 2 || abs(one.viewportHeight - other.viewportHeight) > 2
    }

    @concurrent private nonisolated static func sight(
        of light: RemotePageLight, after page: RemotePageLight, apart: Int
    ) async -> RemotePageLight.Sight {
        light.sight(after: page, apart: apart)
    }
}
