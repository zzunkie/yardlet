import Foundation

struct RemotePageLight: Equatable, Sendable {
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

    func isShrunk(from whole: RemotePageLight) -> Bool {
        guard width == whole.width, height == whole.height, width >= 16, height >= 16 else { return false }
        let unchanged = Self.likeness(values, whole.values)
        guard unchanged < 0.8 else { return false }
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
        guard closest.alike >= 0.7 else { return false }
        let best = max(closest.alike, alike(closest.percent - 0.5), alike(closest.percent + 0.5))
        return best >= 0.85 && best - unchanged >= 0.2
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
        guard spread > count * 9, otherSpread > count * 9 else { return 0 }
        return shared / (spread * otherSpread).squareRoot()
    }
}

@MainActor
final class RemoteShrunkPages {
    static let patience: Duration = .milliseconds(600)

    private var whole: (frame: RemoteBrowserModel.Frame, light: RemotePageLight?)?
    private var read: (number: Int, light: RemotePageLight?)?
    private var heldSince: ContinuousClock.Instant?

    var hasPage: Bool { whole != nil }

    func shown(_ frame: RemoteBrowserModel.Frame) {
        whole = (frame, read?.number == frame.number ? read?.light : nil)
        read = nil
        heldSince = nil
    }

    func forget() {
        whole = nil
        read = nil
        heldSince = nil
    }

    func holds(_ frame: RemoteBrowserModel.Frame, now: () -> ContinuousClock.Instant = { .now }) async -> Bool {
        guard let page = whole, page.frame.viewportWidth == frame.viewportWidth, page.frame.viewportHeight == frame.viewportHeight,
              page.frame.width == frame.width, page.frame.height == frame.height else { return false }
        var known = page.light
        if known == nil { known = await RemotePageLight.read(page.frame.image) }
        let light = await RemotePageLight.read(frame.image)
        guard whole?.frame == page.frame else { return false }
        whole?.light = known
        read = (frame.number, light)
        guard let known, let light, await Self.isShrunk(light, from: known) else {
            heldSince = nil
            return false
        }
        let since = heldSince ?? now()
        heldSince = since
        return now() - since < Self.patience
    }

    @concurrent private nonisolated static func isShrunk(_ light: RemotePageLight, from whole: RemotePageLight) async -> Bool {
        light.isShrunk(from: whole)
    }
}
