#if DEBUG
@MainActor
enum ViewBodyCensus {
    enum Body: Hashable, Sendable {
        case mainWindow
        case sidebarRow
        case composer
        case taskSurface
        case sessionRail
        case conversationTurn
        case conversationTurnShow
        case conversationHeightInvalidation
        case conversationTurnHosting
        case conversationRowLaidOut
        case personalAgentAvatar
        case conversationTimeline
        case conversationPinnedMessage
        case conversationTurnMarks
        case conversationPlanDock
        case conversationLayout
        case sidebarRowPlaced
        case personalAgentContent
        case personalAgentOutputs
        case personalAgentConversation
        case personalAgentStatus
        case personalAgentReplyRow
        case personalAgentReplyRowGraph
        case personalAgentReplyRowHosting
        case personalAgentImage
        case desk
        case deskRow
        case deskAxis
        case calendarDays
    }

    static var isEnabled = false
    private(set) static var counts: [Body: Int] = [:]

    static func note(_ body: Body) {
        guard isEnabled else { return }
        counts[body, default: 0] += 1
    }

    static func reset() { counts = [:] }

    static subscript(body: Body) -> Int { counts[body] ?? 0 }
}
#endif
