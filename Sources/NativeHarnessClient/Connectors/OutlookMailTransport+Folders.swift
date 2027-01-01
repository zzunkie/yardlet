import Foundation
import YardletAgentTools

extension OutlookMailTransport {
    func inbox(_ part: MailInboxPart, pageToken: String?) async throws -> MailPage {
        let path = ["me", "mailFolders", "inbox", "messages"]
        switch part {
        case .all: return try await page(path, pageToken: pageToken)
        case .primary: return try await page(path, pageToken: pageToken, filter: "inferenceClassification eq 'focused'")
        case .promotions: return try await page(path, pageToken: pageToken, filter: "inferenceClassification eq 'other'")
        }
    }

    func find(_ search: MailSearchQuery, pageToken: String?) async throws -> MailPage {
        let json: ToolJSON
        if let pageToken {
            json = try await api.get(page: pageToken)
        } else {
            let path = try search.folderID.map { ["me", "mailFolders", try GraphAPI.segment($0), "messages"] } ?? ["me", "messages"]
            var query = [URLQueryItem(name: "$top", value: String(Self.pageSize)), URLQueryItem(name: "$select", value: Self.listFields)]
            switch search.graphRequest() {
            case let .search(terms): query.append(URLQueryItem(name: "$search", value: terms))
            case let .filter(filter):
                query += [URLQueryItem(name: "$filter", value: filter), URLQueryItem(name: "$orderby", value: "receivedDateTime desc")]
            }
            json = try await api.get(path, query)
        }
        return MailPage(threads: Self.threads(json["value"]?.arrayValue ?? [], account: account),
                        nextPageToken: json["@odata.nextLink"]?.stringValue)
    }

    func createFolder(_ name: String, under parentID: String?) async throws -> String {
        let name = try MailFolderName.checked(name)
        let path = try parentID.map { ["me", "mailFolders", try GraphAPI.segment($0), "childFolders"] } ?? ["me", "mailFolders"]
        let created = try await api.post(path, .object(["displayName": .string(name)]))
        guard let id = created["id"]?.stringValue else { throw GraphAPI.Failure.unreadableAnswer }
        return id
    }

    func renameFolder(_ folderID: String, to name: String) async throws {
        let name = try MailFolderName.checked(name)
        try await ownFolder(folderID)
        _ = try await api.patch(["me", "mailFolders", try GraphAPI.segment(folderID)], .object(["displayName": .string(name)]))
    }

    func deleteFolder(_ folderID: String) async throws {
        try await ownFolder(folderID)
        try await api.delete(["me", "mailFolders", try GraphAPI.segment(folderID)])
    }

    func messageCount(in folderID: String) async throws -> Int {
        let json = try await api.get(["me", "mailFolders", try GraphAPI.segment(folderID)],
                                     [URLQueryItem(name: "$select", value: "totalItemCount")])
        return Self.integer(json["totalItemCount"]) ?? 0
    }

    func emptyFolder(_ folderID: String) async throws -> MailEmptyResult {
        let allowed = try await Set(["deleteditems", "junkemail"].asyncMapping { try await self.folderID($0) })
        let target = Self.wellKnownNames.contains(folderID) ? try await self.folderID(folderID) : folderID
        guard allowed.contains(target) else { throw MailFailure.unsupported }
        var deleted: Set<String> = []
        var refused: Set<String> = []
        var next: String?
        while true {
            let json = if let next {
                try await api.get(page: next)
            } else {
                try await api.get(["me", "mailFolders", try GraphAPI.segment(target), "messages"],
                                  [URLQueryItem(name: "$select", value: "id"), URLQueryItem(name: "$top", value: "100")])
            }
            let ids = (json["value"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }.filter { !refused.contains($0) && !deleted.contains($0) }
            guard !ids.isEmpty else {
                guard let link = json["@odata.nextLink"]?.stringValue else { break }
                next = link
                continue
            }
            next = nil
            let requests = try ids.enumerated().map { index, id in
                (id: String(index), method: "POST", path: ["me", "messages", try GraphAPI.segment(id), "permanentDelete"])
            }
            let statuses = try await api.batch(requests)
            for (index, id) in ids.enumerated() {
                if let status = statuses[String(index)], (200..<300).contains(status) || status == 404 {
                    deleted.insert(id)
                } else {
                    refused.insert(id)
                }
            }
        }
        return MailEmptyResult(deleted: deleted.count, failed: refused.count)
    }

    func folderWebURL(_ folder: MailFolder) async -> URL? { nil }

    private func ownFolder(_ folderID: String) async throws {
        guard !Self.wellKnownNames.contains(folderID) else { throw MailFailure.unsupported }
        for name in Self.wellKnownNames where (try? await self.folderID(name)) == folderID { throw MailFailure.unsupported }
    }
}

extension Sequence {
    func asyncMapping<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var values: [T] = []
        for element in self { values.append(try await transform(element)) }
        return values
    }
}
