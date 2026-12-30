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

    static func agentLabel(_ agent: BotFaceDrawingAgent) -> String {
        guard let account = agent.account?.trimmingCharacters(in: .whitespacesAndNewlines), !account.isEmpty else {
            return L10n.format("Draws with %@", agent.name)
        }
        return L10n.format("Draws with %@ · %@", agent.name, account)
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
