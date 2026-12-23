import Foundation

public struct RemoteFramePieces: Sendable {
    #if canImport(Darwin) || os(Windows)
    public static let platformSplitsFrames = false
    #else
    public static let platformSplitsFrames = true
    #endif

    public enum Outcome: Equatable, Sendable {
        case read
        case held
        case unreadable
    }

    public struct TooLong: Error {}

    public let limit: Int
    public let joinsPieces: Bool
    private var held = Data()

    public init(limit: Int, joinsPieces: Bool = Self.platformSplitsFrames) {
        self.limit = limit
        self.joinsPieces = joinsPieces
    }

    public mutating func add(_ piece: Data, read: (Data) throws -> Bool) throws -> Outcome {
        let bytes = held.isEmpty ? piece : held + piece
        held = Data()
        guard bytes.count <= limit else { throw TooLong() }
        if try read(bytes) { return .read }
        guard joinsPieces, bytes.count < limit else { return .unreadable }
        held = bytes
        return .held
    }
}
