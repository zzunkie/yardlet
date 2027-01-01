import Foundation
import YardletAgentTools

extension GmailMailTransport {
    func createFolder(_ name: String, under parentID: String?) async throws -> String {
        let name = try MailFolderName.checked(name, delimiter: "/")
        var path = name
        if let parentID { path = try await labelName(parentID) + "/" + name }
        let created = try await api.post("users/me/labels", .object([
            "name": .string(path),
            "labelListVisibility": .string("labelShow"),
            "messageListVisibility": .string("show"),
        ]))
        guard let id = created["id"]?.stringValue else { throw GmailAPI.Failure.unreadableAnswer }
        return id
    }

    func renameFolder(_ folderID: String, to name: String) async throws {
        let name = try MailFolderName.checked(name, delimiter: "/")
        let labels = try await userLabels()
        guard let old = labels.first(where: { $0.id == folderID })?.name else { throw MailFailure.noSuchFolder }
        let parent = old.split(separator: "/").dropLast().joined(separator: "/")
        let new = parent.isEmpty ? name : parent + "/" + name
        guard new != old else { return }
        _ = try await api.patch("users/me/labels/\(try GmailAPI.segment(folderID))", .object(["name": .string(new)]))
        for label in labels where label.name.hasPrefix(old + "/") {
            let renamed = new + label.name.dropFirst(old.count)
            _ = try await api.patch("users/me/labels/\(try GmailAPI.segment(label.id))", .object(["name": .string(renamed)]))
        }
    }

    func deleteFolder(_ folderID: String) async throws {
        guard try await userLabels().contains(where: { $0.id == folderID }) else { throw MailFailure.noSuchFolder }
        try await api.delete("users/me/labels/\(try GmailAPI.segment(folderID))")
    }

    func messageCount(in folderID: String) async throws -> Int {
        let json = try await api.get("users/me/labels/\(try GmailAPI.segment(folderID))")
        return Self.integer(json["threadsTotal"]) ?? 0
    }

    func emptyFolder(_ folderID: String) async throws -> MailEmptyResult { throw MailFailure.unsupported }

    func folderWebURL(_ folder: MailFolder) async -> URL? {
        let place: String? = switch folder.role {
        case .inbox: "inbox"
        case .starred: "starred"
        case .sent: "sent"
        case .drafts: "drafts"
        case .archive: "all"
        case .spam: "spam"
        case .trash: "trash"
        case .label: nil
        }
        var components = URLComponents(string: "https://mail.google.com/mail/")
        components?.queryItems = [URLQueryItem(name: "authuser", value: account.address)]
        var label = folder.name
        if place == nil, let name = try? await labelName(folder.id) { label = name }
        components?.fragment = place ?? "label/" + label
        return components?.url
    }

    private func labelName(_ id: String) async throws -> String {
        guard let name = try await api.get("users/me/labels/\(try GmailAPI.segment(id))")["name"]?.stringValue else {
            throw MailFailure.noSuchFolder
        }
        return name
    }

    private func userLabels() async throws -> [(id: String, name: String)] {
        let json = try await api.get("users/me/labels")
        return (json["labels"]?.arrayValue ?? []).compactMap { label in
            guard label["type"]?.stringValue == "user", let id = label["id"]?.stringValue,
                  let name = label["name"]?.stringValue else { return nil }
            return (id, name)
        }
    }
}
