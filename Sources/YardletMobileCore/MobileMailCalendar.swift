import YardletRemote

/// What a phone's Mail or Calendar tab says before it can show the host's mail or calendar (§15.38): the first thing
/// missing, from the connection down to a connected account.
public enum MobileMailCalendar {
    public enum Kind: String, Sendable {
        case mail
        case calendar
    }

    public enum Availability: String, Equatable, Sendable {
        /// Not connected to the host.
        case disconnected
        /// The host's snapshot does not offer this kind (`hostMail`, `hostCalendar`).
        case hostUnsupported
        /// The host's `mailCalendarState` has not come yet.
        case checking
        /// This device lacks the Mail and Calendar permission.
        case notPermitted
        /// The host has no account of this kind connected.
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
