import Foundation

struct TaskMessageSender: Equatable {
    enum Face: Equatable {
        case harness(HarnessKind)
        case bot(id: String, look: BotFaceSource?)
        case task
        case schedule
        case externalAgent
    }

    enum Relation: Equatable {
        case subtask
        case parentTask
        case otherTask
        case itself
        case externalAgent
    }

    struct Peer: Equatable {
        var title: String?
        var harness: HarnessKind?
        var startedFromTaskID: UUID?
    }

    struct Receiver: Equatable {
        var id: UUID?
        var startedFromTaskID: UUID?
        var device: String?
    }

    var name: String
    var face: Face
    var relation: Relation
    var device: String?
    var openableTaskID: UUID?

    var relationLabel: String? {
        switch relation {
        case .subtask: L10n.string("Subtask")
        case .parentTask: L10n.string("Parent task")
        case .itself: L10n.string("Scheduled task")
        case .externalAgent: L10n.string("External agent")
        case .otherTask: nil
        }
    }

    var detail: String? {
        let words = [relationLabel, device].compactMap { $0 }
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }

    static func resolve(_ message: TaskMessage, receiver: Receiver, peer: Peer?, isBot: Bool = false,
                        botLook: BotFaceSource? = nil, canOpen: Bool) -> Self {
        let senderID = UUID(uuidString: message.senderID)
        let relation = relation(of: message, senderID: senderID, receiver: receiver, peer: peer)
        let face: Face = if relation == .externalAgent {
            .externalAgent
        } else if isBot {
            .bot(id: message.senderID, look: botLook)
        } else if let harness = peer?.harness {
            .harness(harness)
        } else {
            relation == .itself ? .schedule : .task
        }
        let opens = canOpen && relation != .itself && relation != .externalAgent
        return Self(name: name(of: message, peer: peer), face: face, relation: relation, device: receiver.device,
                    openableTaskID: opens ? senderID : nil)
    }

    private static func relation(of message: TaskMessage, senderID: UUID?, receiver: Receiver, peer: Peer?) -> Relation {
        switch message.relation {
        case .external: return .externalAgent
        case .itself: return .itself
        case .parent: return .parentTask
        case .task: break
        }
        guard let senderID else { return .otherTask }
        if senderID == receiver.id { return .itself }
        if receiver.startedFromTaskID == senderID { return .parentTask }
        if let receiverID = receiver.id, peer?.startedFromTaskID == receiverID { return .subtask }
        return .otherTask
    }

    private static func name(of message: TaskMessage, peer: Peer?) -> String {
        for candidate in [peer?.title, message.senderName] {
            if let name = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        }
        return L10n.string("Another task")
    }
}

struct TaskMessageSenderLookup {
    var receiver: @MainActor () -> TaskMessageSender.Receiver
    var peer: @MainActor (UUID) -> TaskMessageSender.Peer?
    var isBot: @MainActor (String) -> Bool = { _ in false }
    var botLook: @MainActor (String) -> BotFaceSource? = { _ in nil }

    @MainActor
    func sender(of message: TaskMessage, canOpen: Bool) -> TaskMessageSender {
        let peer = UUID(uuidString: message.senderID).flatMap(peer)
        let isBot = isBot(message.senderID)
        return TaskMessageSender.resolve(message, receiver: receiver(), peer: peer, isBot: isBot,
                                         botLook: isBot ? botLook(message.senderID) : nil, canOpen: canOpen)
    }
}
