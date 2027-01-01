import Foundation
import YardletAgentTools

struct GmailMovePlan: Equatable {
    let sent: MailThreadChange?
    let undo: MailThreadChange?

    init(_ change: MailThreadChange, labels: [Set<String>]) {
        func some(_ label: String) -> Bool { labels.contains { $0.contains(label) } }
        func all(_ label: String) -> Bool { labels.allSatisfy { $0.contains(label) } }
        let allMail = GmailMailTransport.allMail
        let home = some("INBOX") ? "INBOX" : allMail
        switch change {
        case .read, .starred:
            (sent, undo) = (change, change.plainUndo)
        case .archived:
            (sent, undo) = some("INBOX") ? (change, .moved(from: allMail, to: "INBOX")) : (nil, nil)
        case .notSpam:
            (sent, undo) = some("SPAM") ? (change, .spam) : (nil, nil)
        case .untrash:
            (sent, undo) = some("TRASH") ? (change, .trashed) : (nil, nil)
        case .spam:
            (sent, undo) = all("SPAM") ? (nil, nil) : (change, home == allMail ? .moved(from: "SPAM", to: allMail) : .notSpam)
        case .trashed, .moved(_, "TRASH"):
            (sent, undo) = all("TRASH") ? (nil, nil) : (.trashed, .moved(from: "TRASH", to: home))
        case let .moved(from, to):
            let source = from != allMail && some(from) ? from : allMail
            let adds = to != allMail && !all(to)
            guard source != to, adds || source != allMail else {
                (sent, undo) = (nil, nil)
                return
            }
            (sent, undo) = (.moved(from: source, to: to), .moved(from: adds ? to : allMail, to: source))
        }
    }

    static func isFolder(_ label: String) -> Bool {
        !["UNREAD", "STARRED", "IMPORTANT", "CHAT"].contains(label) && !label.hasPrefix("CATEGORY_")
    }
}

extension GmailMailTransport {
    func labels(of threadID: String) async throws -> [Set<String>] {
        let json = try await api.get("users/me/threads/\(try GmailAPI.segment(threadID))",
                                     [URLQueryItem(name: "format", value: "minimal")])
        guard let messages = json["messages"]?.arrayValue, !messages.isEmpty else { throw GmailAPI.Failure.unreadableAnswer }
        return messages.map { Set($0["labelIds"]?.arrayValue?.compactMap(\.stringValue) ?? []) }
    }
}
