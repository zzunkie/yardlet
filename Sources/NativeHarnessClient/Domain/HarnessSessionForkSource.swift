import Foundation

struct HarnessSessionForkSource: Codable, Hashable, Sendable {
    let providerSessionID: String
    let throughMessageID: String
}

protocol HarnessSessionForkConfiguring: Actor {
    func setSessionForkSource(_ source: HarnessSessionForkSource?, for localSessionID: UUID) async throws
}

protocol HarnessSessionForkOnStartConfiguring: Actor {
    func setForkedProviderSessionID(_ providerSessionID: String?, for localSessionID: UUID) async throws
}

protocol HarnessNewSessionConfiguring: Actor {
    func setNewSessionID(_ providerSessionID: String?, for localSessionID: UUID) async throws
}

enum HarnessSessionBranchMethod: Equatable, Sendable {
    case savedConversation
    case attachedSession
    case agentSession
}

protocol HarnessSessionBranching: Actor {
    nonisolated var sessionBranchMethod: HarnessSessionBranchMethod? { get }
    nonisolated var knowsSessionBranchMethod: Bool { get }
}

extension HarnessSessionBranching {
    nonisolated var knowsSessionBranchMethod: Bool { true }
}

enum BranchPlacement: Sendable {
    case sidebar
    case sidebarInBackground
    case sidePanel
}

enum BranchPoint: Hashable, Sendable {
    case start
    case turn(String)
    case latest
}
