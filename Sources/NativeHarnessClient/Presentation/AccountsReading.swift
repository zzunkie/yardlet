enum AccountsReading: Equatable, Sendable {
    case known
    case reading
    case refused(String)
}
