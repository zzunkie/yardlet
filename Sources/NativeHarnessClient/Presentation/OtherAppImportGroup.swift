import Foundation

struct OtherAppImportGroup: Identifiable {
    let destination: ConversationImportDestination
    let conversations: [ImportableConversation]
    var id: String { destination.id }

    static func groups(_ conversations: [ImportableConversation],
                       destinations: [String: ConversationImportDestination]) -> [OtherAppImportGroup] {
        Dictionary(grouping: conversations) { destinations[$0.id] ?? .chats }
            .map { destination, conversations in
                OtherAppImportGroup(destination: destination, conversations: conversations.sorted { $0.updatedAt > $1.updatedAt })
            }
            .sorted { lhs, rhs in
                if lhs.destination.isChats != rhs.destination.isChats { return !lhs.destination.isChats }
                let lhsLatest = lhs.conversations.first?.updatedAt ?? .distantPast
                let rhsLatest = rhs.conversations.first?.updatedAt ?? .distantPast
                return lhsLatest == rhsLatest ? lhs.destination.name < rhs.destination.name : lhsLatest > rhsLatest
            }
    }
}
