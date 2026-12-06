import YardletRemote

public enum MobileMailCalendar {
    public enum Kind: String, Sendable {
        case mail
        case calendar
    }

    public enum Availability: String, Equatable, Sendable {
        case disconnected
        case hostUnsupported
        case checking
        case notPermitted
        case noService
        case ready
    }

    public static func availability(_ kind: Kind, connected: Bool, hostMail: Bool, hostCalendar: Bool,
                                    state: RemoteMailCalendarState?) -> Availability {
        guard connected else { return .disconnected }
        guard kind == .mail ? hostMail : hostCalendar else { return .hostUnsupported }
        guard let state else { return .checking }
        guard state.permitted else { return .notPermitted }
        guard kind == .mail ? state.mailbox : state.calendar else { return .noService }
        return .ready
    }
}
