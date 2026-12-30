import Foundation

struct LastWords: Sendable {
    static let window: Duration = .seconds(20)
    private static let step: Duration = .seconds(1)

    private struct Piece {
        let start: ContinuousClock.Instant
        var data: Data
    }

    private let limit: Int
    private var pieces: [Piece] = []

    init(limit: Int = 16 * 1024) {
        self.limit = limit
    }

    mutating func add(_ data: Data, at now: ContinuousClock.Instant) {
        pieces.removeAll { now - $0.start > Self.window }
        if let last = pieces.indices.last, now - pieces[last].start < Self.step {
            pieces[last].data = Self.tail(of: pieces[last].data + data, limit)
        } else {
            pieces.append(Piece(start: now, data: Self.tail(of: data, limit)))
        }
    }

    func text(before end: ContinuousClock.Instant) -> String {
        let recent = pieces.filter { end - $0.start <= Self.window }.reduce(into: Data()) { $0.append($1.data) }
        return PrintedErrors.text(Self.tail(of: recent, limit)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func tail(of data: Data, _ limit: Int) -> Data {
        data.count > limit ? Data(data.suffix(limit).drop { $0 & 0xC0 == 0x80 }) : data
    }
}
