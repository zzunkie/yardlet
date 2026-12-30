import Foundation

enum BotFacePickerTab: String, CaseIterable, Sendable {
    case pick, draw, own

    var title: String {
        switch self {
        case .pick: L10n.string("Pick")
        case .draw: L10n.string("Draw")
        case .own: L10n.string("My image")
        }
    }
}

enum BotFaceChoice: Equatable, Sendable {
    case creature(BotCreatureLook)
    case image(Data, crop: BotFaceCrop)
}

struct BotFaceDrawing: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case drawing
        case failed(String)
    }

    var description = ""
    var phase = Phase.idle

    var canStart: Bool {
        phase != .drawing && !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func agentLabel(_ agent: BotFaceDrawingAgent, among agents: [BotFaceDrawingAgent] = []) -> String {
        guard let account = shown(agent.account) else { return L10n.format("Draws with %@", agent.name) }
        let local = localPart(account)
        let shared = agents.contains { other in
            other != agent && other.name == agent.name && shown(other.account).flatMap(localPart) == local
        }
        return L10n.format("Draws with %@ · %@", agent.name, shared ? account : local ?? account)
    }

    private static func shown(_ account: String?) -> String? {
        guard let account = account?.trimmingCharacters(in: .whitespacesAndNewlines), !account.isEmpty else { return nil }
        return account
    }

    private static func localPart(_ account: String) -> String? {
        guard let at = account.firstIndex(of: "@"), at != account.startIndex else { return nil }
        return String(account[..<at])
    }

    static func failure(_ error: any Error) -> String {
        switch error as? BotFaceDrawerError {
        case .nothingToDraw: L10n.string("Describe what to draw first.")
        case .cannotDraw: L10n.string("This agent cannot draw pictures.")
        case .noPicture: L10n.string("The agent answered without a picture. Try again.")
        case .failed, .none: L10n.string("The picture could not be drawn. Try again.")
        }
    }
}
