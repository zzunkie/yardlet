import Foundation
import YardletAgentTools

extension OutlookMailTransport {
    static let folderFields = "id,displayName,unreadItemCount,childFolderCount"
    static let deepest = 16

    func folders() async throws -> [MailFolder] {
        var folders: [MailFolder] = []
        var holders: [String] = []
        for known in Self.wellKnown {
            guard let json = try? await api.get(["me", "mailFolders", known.name],
                                                [URLQueryItem(name: "$select", value: Self.folderFields + ",totalItemCount")]),
                  let id = json["id"]?.stringValue else { continue }
            let count = known.role == .drafts ? Self.integer(json["totalItemCount"]) : Self.integer(json["unreadItemCount"])
            folders.append(MailFolder(id: id, name: json["displayName"]?.stringValue ?? known.name, role: known.role,
                                      unreadCount: known.role == .inbox || known.role == .spam || known.role == .drafts ? count : nil))
            if Self.hasChildren(json) { holders.append(id) }
        }
        let known = Set(folders.map(\.id))
        let top = try await listing(["me", "mailFolders"]).filter { !known.contains($0["id"]?.stringValue ?? "") }
        return Self.flattened(top, under: try await nested(in: holders, top), system: folders)
    }

    private static func hasChildren(_ folder: ToolJSON) -> Bool { (integer(folder["childFolderCount"]) ?? 0) > 0 }

    private func nested(in holders: [String], _ top: [ToolJSON]) async throws -> [String: [ToolJSON]] {
        func parents(_ level: [ToolJSON]) -> [String] { level.filter(Self.hasChildren).compactMap { $0["id"]?.stringValue } }
        var found: [String: [ToolJSON]] = [:]
        var level = holders + parents(top)
        for _ in 0..<Self.deepest {
            level = level.withoutRepeats().filter { found[$0] == nil }
            guard !level.isEmpty else { break }
            let next = try await children(of: level)
            found.merge(next) { first, _ in first }
            level = parents(next.values.flatMap { $0 })
        }
        return found
    }

    private func children(of parents: [String]) async throws -> [String: [ToolJSON]] {
        var found: [String: [ToolJSON]] = [:]
        for start in stride(from: 0, to: parents.count, by: Self.parallelChanges) {
            let batch = parents[start..<min(start + Self.parallelChanges, parents.count)]
            try await withThrowingTaskGroup(of: (String, [ToolJSON]).self) { group in
                for id in batch {
                    group.addTask { (id, try await listing(["me", "mailFolders", try GraphAPI.segment(id), "childFolders"])) }
                }
                for try await (id, list) in group { found[id] = list }
            }
        }
        return found
    }

    private func listing(_ path: [String]) async throws -> [ToolJSON] {
        var json = try await api.get(path, [URLQueryItem(name: "$top", value: "100"),
                                            URLQueryItem(name: "$select", value: Self.folderFields)])
        var list = json["value"]?.arrayValue ?? []
        var read: Set<String> = []
        while let next = json["@odata.nextLink"]?.stringValue, read.insert(next).inserted {
            json = try await api.get(page: next)
            list += json["value"]?.arrayValue ?? []
        }
        return list
    }

    static func flattened(_ top: [ToolJSON], under children: [String: [ToolJSON]], system: [MailFolder]) -> [MailFolder] {
        var seen = Set(system.map(\.id))
        var folders: [MailFolder] = []
        func add(_ list: [ToolJSON], depth: Int, within: String?) {
            guard depth <= deepest else { return }
            let named = list.compactMap { folder in folder["displayName"]?.stringValue.map { (name: $0, folder: folder) } }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for (name, folder) in named {
                guard let id = folder["id"]?.stringValue, seen.insert(id).inserted else { continue }
                folders.append(MailFolder(id: id, name: name, role: .label, unreadCount: integer(folder["unreadItemCount"]),
                                          depth: depth, within: within))
                add(children[id] ?? [], depth: depth + 1, within: within)
            }
        }
        for folder in system {
            folders.append(folder)
            add(children[folder.id] ?? [], depth: 1, within: folder.id)
        }
        add(top, depth: 0, within: nil)
        return folders
    }
}
