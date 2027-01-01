import Foundation
import YardletRemote

struct ImportableConversation: Identifiable, Equatable, Sendable {
    let harness: HarnessKind
    let providerSessionID: String
    let title: String
    let workspaceURL: URL
    let updatedAt: Date
    let isOpenElsewhere: Bool
    var snippet: String? = nil
    var workspaceOrigin: WorkspaceGitOrigin? = nil
    var providerOptions: [String: String] = [:]
    var parentProviderSessionID: String? = nil
    var additionalDirectories: [URL] = []

    var id: String { harness.rawValue + ":" + providerSessionID }
}

extension ImportableConversation {
    static func canBeOpenElsewhere(_ harness: HarnessKind) -> Bool { harness == .claudeCode }

    init(codex thread: CodexThreadSummary, snippet: String? = nil) {
        self.init(harness: .codex, providerSessionID: thread.id,
                  title: thread.title.isEmpty
                      ? (thread.preview.isEmpty ? L10n.string("Imported Codex task") : thread.preview) : thread.title,
                  workspaceURL: thread.workspaceURL, updatedAt: thread.lastActivityAt, isOpenElsewhere: false,
                  snippet: snippet)
        parentProviderSessionID = TaskLineage.codexParentThreadID(forkedFromID: thread.forkedFromID, parentThreadID: nil)
    }
}

struct ImportableConversationPage: Equatable, Sendable {
    var conversations: [ImportableConversation]
    var nextCursor: String? = nil

    func appending(_ next: ImportableConversationPage) -> ImportableConversationPage {
        var seen = Set(conversations.map(\.id))
        return ImportableConversationPage(conversations: conversations + next.conversations.filter { seen.insert($0.id).inserted },
                                          nextCursor: next.nextCursor)
    }
}

enum ClaudeConversationCatalog {
    static func projectFolderName(for workspace: URL, rules: PathRules = .current) -> String {
        let path = rules.nativePath(of: workspace.standardizedFileURL).precomposedStringWithCanonicalMapping
        return String(path.utf16.map { unit -> Character in
            switch unit {
            case 48...57, 65...90, 97...122: Character(UnicodeScalar(UInt8(unit)))
            default: "-"
            }
        })
    }

    static func conversations(
        in workspace: URL,
        configDirectory: URL,
        limit: Int = 50
    ) -> [ImportableConversation] {
        let folder = configDirectory.appending(path: "projects", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
            .appending(path: projectFolderName(for: workspace), directoryHint: .isDirectory)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]) else { return [] }
        let running = runningSessionIDs(configDirectory: configDirectory)
        let transcripts = files.compactMap { url -> (URL, Date)? in
            guard url.pathExtension == "jsonl", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 > $1.1 }.prefix(limit)
        return transcripts.compactMap { url, modified in
            let id = url.deletingPathExtension().lastPathComponent.lowercased()
            guard let title = title(of: url) else { return nil }
            return ImportableConversation(harness: .claudeCode, providerSessionID: id, title: title,
                workspaceURL: workspace, updatedAt: modified, isOpenElsewhere: running.contains(id))
        }
    }

    static func recentConversations(configDirectory: URL, limit: Int = 200) -> [ImportableConversation] {
        let projects = configDirectory.appending(path: "projects", directoryHint: .isDirectory).resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])) ?? []
        let transcripts = folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles])) ?? []).compactMap { url -> (URL, Date)? in
                guard url.pathExtension == "jsonl", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                      let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
                return (url, values.contentModificationDate ?? .distantPast)
            }
        }.sorted { $0.1 > $1.1 }.prefix(limit)
        let running = runningSessionIDs(configDirectory: configDirectory)
        return transcripts.compactMap { url, modified in
            let id = url.deletingPathExtension().lastPathComponent.lowercased()
            guard let workspace = workingFolder(of: url), let title = title(of: url) else { return nil }
            return ImportableConversation(harness: .claudeCode, providerSessionID: id, title: title,
                workspaceURL: workspace, updatedAt: modified, isOpenElsewhere: running.contains(id))
        }
    }

    static func workingFolder(of url: URL) -> URL? {
        guard let handle = try? FileHandle.reading(url) else { return nil }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 65_536)) ?? Data()
        let marker = Data(#""cwd":"#.utf8)
        for line in head.split(separator: 10) where line.range(of: marker) != nil {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line)),
                  let cwd = value["cwd"]?.stringValue, PathRules.current.isAbsolute(cwd) else { continue }
            return URL(filePath: cwd, directoryHint: .isDirectory)
        }
        return nil
    }

    static func transcriptURL(sessionID: String, workspace: URL, configDirectory: URL) -> URL? {
        guard UUID(uuidString: sessionID) != nil else { return nil }
        let file = configDirectory.appending(path: "projects", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
            .appending(path: projectFolderName(for: workspace), directoryHint: .isDirectory)
            .appending(path: sessionID.lowercased() + ".jsonl")
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true else { return nil }
        return file
    }

    static func title(of url: URL) -> String? {
        guard let handle = try? FileHandle.reading(url) else { return nil }
        defer { try? handle.close() }
        let chunk = 262_144
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(chunk) ? size - UInt64(chunk) : 0)
        let tail = (try? handle.readToEnd()) ?? Data()
        var generated: String?
        for line in tail.split(separator: 10).reversed() {
            guard line.count < 16_384,
                  let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line)) else { continue }
            if value["type"]?.stringValue == "custom-title",
               let name = SessionTitleProjection.normalizedProviderTitle(value["customTitle"]?.stringValue) {
                return name
            }
            if generated == nil, value["type"]?.stringValue == "ai-title" {
                generated = SessionTitleProjection.normalizedProviderTitle(value["aiTitle"]?.stringValue)
            }
        }
        if let generated { return generated }
        try? handle.seek(toOffset: 0)
        let head = (try? handle.read(upToCount: chunk)) ?? Data()
        let marker = Data(#""type":"ai-title""#.utf8)
        for line in head.split(separator: 10).reversed() where line.range(of: marker) != nil {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line)),
                  let title = SessionTitleProjection.normalizedProviderTitle(value["aiTitle"]?.stringValue) else { continue }
            return title
        }
        for line in head.split(separator: 10) {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line)),
                  value["type"]?.stringValue == "user", value["isMeta"]?.boolValue != true,
                  value["isSidechain"]?.boolValue != true,
                  !ClaudeSubagentTranscriptReader.isClaudesOwnNotice(value) else { continue }
            let content = value["message"]?["content"]
            let text = content?.stringValue ?? (content?.arrayValue ?? []).compactMap {
                $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil
            }.joined(separator: " ")
            let trimmed = ClaudeHostNotice.stripped(text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("<"), !trimmed.hasPrefix("[Request interrupted") else { continue }
            return String(trimmed.split(whereSeparator: \.isNewline).first ?? Substring(trimmed)).prefix(120)
                .trimmingCharacters(in: .whitespaces)
        }
        return nil
    }
}
