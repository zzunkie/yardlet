import Foundation
import YardletAgentTools
@testable import NativeHarnessClient

final class PersonMail: @unchecked Sendable {
    private let lock = NSLock()
    private var places: [String: Set<String>]
    private var moved: [String] = []
    private(set) var http = RoutedMailHTTP { _, _ in (404, .object([:])) }

    private init(_ places: [String: Set<String>]) { self.places = places }

    func place(_ id: String) -> Set<String> { lock.withLock { places[id] ?? [] } }
    var changed: [String] { lock.withLock { moved } }

    private func change(_ id: String, _ edit: (inout Set<String>) -> Void) {
        lock.withLock {
            edit(&places[id, default: []])
            moved.append(id)
        }
    }

    private static func list(_ key: String, _ items: [ToolJSON]) -> (Int, ToolJSON) { (200, .object([key: .array(items)])) }

    static func gmail(_ places: [String: Set<String>]) -> PersonMail {
        let mail = PersonMail(places)
        let ids = places.keys.sorted()
        let names = ["INBOX", "SENT", "DRAFT", "SPAM", "TRASH", "Label_7"]
        mail.http = RoutedMailHTTP { [unowned mail] _, call in
            let parts = call.path.split(separator: "/").map(String.init)
            if call.path.hasSuffix("/labels") {
                return list("labels", names.map { .object(["id": .string($0), "name": .string($0),
                                                           "type": .string($0 == "Label_7" ? "user" : "system")]) })
            }
            guard parts.count > 4, parts[4] == "threads" else { return (200, .object([:])) }
            guard parts.count > 5 else {
                let asksSent = call.query["q"]?.first?.contains("to:") == true
                let isInbox = call.query["labelIds"] == ["INBOX"]
                let found = ids.filter { isInbox ? mail.place($0).contains("INBOX") : ($0 == "sent") == asksSent }
                return list("threads", found.map { .object(["id": .string($0)]) })
            }
            let id = parts[5]
            if call.method == "POST" {
                mail.change(id) { labels in
                    switch parts.last {
                    case "trash": labels = labels.subtracting(["INBOX"]).union(["TRASH"])
                    case "untrash": labels.remove("TRASH")
                    default: labels = labels.subtracting(call.labels("removeLabelIds")).union(call.labels("addLabelIds"))
                    }
                }
                return (200, .object([:]))
            }
            return list("messages", [.object([
                "id": .string(id + "-1"), "threadId": .string(id), "labelIds": .array(mail.place(id).sorted().map { .string($0) }),
                "internalDate": .string("1760000000000"), "snippet": .string("Notes"),
                "payload": .object(["mimeType": .string("text/plain"), "headers": .array([
                    .object(["name": .string("From"), "value": .string("Ana <s0@acme.example>")]),
                    .object(["name": .string("Subject"), "value": .string(id)]),
                ])]),
            ])])
        }
        return mail
    }

    static func outlook(_ places: [String: Set<String>]) -> PersonMail {
        let mail = PersonMail(places)
        let ids = places.keys.sorted()
        let known = ["inbox", "sentitems", "drafts", "archive", "junkemail", "deleteditems"]
        mail.http = RoutedMailHTTP { [unowned mail] _, call in
            let message = { (id: String) -> ToolJSON in
                .object(["id": .string("m-" + id), "conversationId": .string(id), "subject": .string(id),
                         "from": .object(["emailAddress": .object(["name": .string("Ana"), "address": .string("s0@acme.example")])]),
                         "receivedDateTime": .string("2026-12-01T09:00:00Z"), "isRead": .bool(true), "isDraft": .bool(false),
                         "parentFolderId": .string(mail.place(id).first ?? "")])
            }
            let parts = call.path.split(separator: "/").map(String.init)
            if call.method == "POST", parts.last == "move" {
                let to = call.body?["destinationId"]?.stringValue ?? ""
                mail.change(String(parts[3].dropFirst(2))) { $0 = [known.contains(to) ? "F-" + to : to] }
                return (200, .object(["id": .string(parts[3])]))
            }
            if parts.count == 4, parts[2] == "mailFolders", known.contains(parts[3]) {
                return (200, .object(["id": .string("F-" + parts[3]), "displayName": .string(parts[3])]))
            }
            if call.path.hasSuffix("/mailFolders") {
                return list("value", [.object(["id": .string("F-clients"), "displayName": .string("Clients")])])
            }
            if call.path.hasSuffix("/me/messages") {
                if let filter = call.query["$filter"]?.first, let id = ids.first(where: { filter.contains("'\($0)'") }) {
                    return list("value", [message(id)])
                }
                let asksSent = call.query["$search"]?.first?.contains("to:") == true
                return list("value", ids.filter { ($0 == "sent") == asksSent }.map(message))
            }
            if call.path.hasSuffix("/mailFolders/inbox/messages") {
                return list("value", ids.filter { mail.place($0) == ["F-inbox"] }.map(message))
            }
            return list("value", [])
        }
        return mail
    }
}
