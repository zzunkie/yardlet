enum FileIdentity: Equatable, Sendable {
    case missing
    case unknown
    case file(volume: UInt64, number: UInt64)
}
