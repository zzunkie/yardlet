import Foundation
import YardletRemote

struct RemoteTerminalOutbox {
    struct Piece: Equatable {
        var number: Int
        var bytes: Data
    }

    static let mostWhileOpening = 4_096

    private var pieces: [Piece] = []
    private var length = 0

    var isEmpty: Bool { pieces.isEmpty }
    var count: Int { pieces.reduce(0) { $0 + $1.bytes.count } }

    mutating func add(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        pieces.append(Piece(number: length, bytes: Data(bytes)))
        length += bytes.count
    }

    mutating func take(atMost limit: Int = RemoteProtocol.maxTerminalChunkBytes) -> Piece? {
        guard let number = pieces.first?.number else { return nil }
        var bytes = Data()
        while bytes.count < limit, let next = pieces.first {
            let part = next.bytes.prefix(limit - bytes.count)
            bytes.append(part)
            if part.count == next.bytes.count {
                pieces.removeFirst()
            } else {
                pieces[0].number += part.count
                pieces[0].bytes = Data(next.bytes.dropFirst(part.count))
            }
        }
        return Piece(number: number, bytes: bytes)
    }

    mutating func giveBack(_ piece: Piece) {
        pieces.insert(piece, at: pieces.firstIndex { $0.number >= piece.number } ?? pieces.count)
    }

    mutating func clear() { pieces = [] }
}

struct RemoteTerminalPace {
    static let atOnce = 60.0
    static let perSecond = 40.0

    private var bucket = RemoteRateBucket(capacity: atOnce, perSecond: perSecond)

    mutating func take() -> Bool { bucket.take() }
    mutating func note() { bucket.spend(1) }
}
