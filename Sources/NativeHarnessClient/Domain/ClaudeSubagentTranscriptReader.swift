import Crypto
import Foundation

enum ClaudeTranscriptFileState: Equatable, Sendable {
    case present
    case absent
    case uncertain
}

struct ClaudeSubagentTranscriptReader: Sendable {
    let configDirectory: URL
    var maximumBytes = 8 * 1_048_576
    var maximumEntries = 500
    var idleCompactions: Set<String> = []

    struct SessionSnapshot: Sendable {
        let forkSource: HarnessSessionForkSource
        let transcript: HarnessSubtaskTranscript
    }

    static func fileFingerprints(_ paths: [String], in session: SessionRecord) throws -> [String: String] {
        guard paths.count <= 256 else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This restore changes too many files to review here."))
        }
        let rules = PathRules.current
        let roots = ([session.workspaceURL] + session.additionalRootURLs).map {
            (written: $0.standardizedFileURL, real: $0.resolvingSymlinksInPath().standardizedFileURL)
        }
        var result: [String: String] = [:]
        for path in paths {
            let url = rules.url(for: path, in: session.workspaceURL).standardizedFileURL
            guard let (root, relative) = roots.lazy.compactMap({ written, real in
                (rules.relativePath(of: url, in: real) ?? rules.relativePath(of: url, in: written))
                    .flatMap { $0.isEmpty ? nil : (real, $0) }
            }).first else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("A restore file is outside this project's folders."))
            }
            let components = relative.split(separator: "/").map(String.init)
            let files = ScopedFiles(root: root)
            guard files.isRegularFile(components) else {
                guard files.isAbsent(components) else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("A restore file cannot be safely reviewed."))
                }
                result[path] = "missing"
                continue
            }
            guard let value = try files.data(components, maximumBytes: 32 * 1_048_576, tail: false), !value.truncated else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("A restore file cannot be safely reviewed."))
            }
            result[path] = SHA256.hash(data: value.data).map { String(format: "%02x", $0) }.joined()
        }
        return result
    }

    func readSession(sessionID: String, throughMessageID: String? = nil) throws -> SessionSnapshot? {
        guard let (chain, truncated) = try mainChain(sessionID: sessionID) else { return nil }
        let selected = chain.lastIndex { value in
            value["type"]?.stringValue == "assistant" && value["isMeta"]?.boolValue != true
                && value["isSidechain"]?.boolValue != true
                && value["parent_tool_use_id"]?.stringValue?.isEmpty != false
                && value["uuid"]?.stringValue.flatMap(UUID.init(uuidString:)) != nil
                && (throughMessageID.map { value["uuid"]?.stringValue == $0 } ?? Self.isReply(value))
        }
        guard let selected, let messageID = chain[selected]["uuid"]?.stringValue else {
            throw throughMessageID == nil ? Self.noReply() : sessionUnavailable()
        }
        return SessionSnapshot(forkSource: .init(providerSessionID: sessionID, throughMessageID: messageID),
            transcript: projectChain(Array(chain.prefix(selected + 1)), sessionID: sessionID, wasTruncated: truncated))
    }

    func readConversation(sessionID: String) throws -> HarnessSubtaskTranscript? {
        guard let read = try mainChainRead(sessionID: sessionID, crossesCompactions: true) else { return nil }
        return projectChain(read.chain, sessionID: sessionID, wasTruncated: read.truncated,
                            startsInsideConversation: read.startsInsideConversation)
    }

    func readNewest(sessionID: String, bytes: Int) throws -> ClaudeTranscriptRead? {
        guard let path = try transcriptPath(sessionID: sessionID) else { return nil }
        guard let file = projectFiles.openRegularFile(path) else { throw sessionUnavailable() }
        var budget = bytes
        while true {
            let (data, start) = try file.lines(from: max(0, file.size - Int64(budget)), to: file.size)
            let scan = try self.scan(data, at: start, sessionID: sessionID)
            if scan.leaf == nil, start > 0, budget < ClaudeTranscriptTail.placeBytes {
                budget = ClaudeTranscriptTail.budget(after: budget)
                continue
            }
            let walk = try Self.walk(from: scan.leaf, in: scan.records, crossesCompactions: true, failure: unavailable())
            let hasEarlier = start > 0 && walk.missingParent != nil
            let chain = Self.restoringParallelToolResults(walk.chain, records: scan.records).compactMap { scan.values[$0] }
            let projection = projectChainDetailed(chain, sessionID: sessionID, wasTruncated: false,
                                                  startsInsideConversation: hasEarlier,
                                                  limit: TranscriptBuilder.maximumEntryLimit, keepsLeadingPart: true)
            let entries = projection.transcript.entries
            let contextUsage = ClaudeTranscriptContextUsage.latest(in: chain)
            if hasEarlier, !entries.contains(where: \.opensTurn) {
                return ClaudeTranscriptRead(entries: entries, window: ClaudeTranscriptWindow(
                    sessionID: sessionID, file: file.identity, end: file.size, bytes: budget, start: start,
                    records: scan.records, seamRecord: nil, seamEntry: nil, partialRecord: walk.chain.last,
                    partialEntry: entries.last?.id, hasEarlierRecords: true), contextUsage: contextUsage)
            }
            if let leadingPartEnd = projection.leadingPartEnd {
                return ClaudeTranscriptRead(entries: entries, window: ClaudeTranscriptWindow(
                    sessionID: sessionID, file: file.identity, end: file.size, bytes: budget, start: start,
                    records: scan.records, seamRecord: projection.firstTurnSource,
                    seamEntry: entries.first(where: \.opensTurn)?.id, partialEntry: leadingPartEnd,
                    hasEarlierRecords: true), contextUsage: contextUsage)
            }
            return ClaudeTranscriptRead(entries: entries, window: ClaudeTranscriptWindow(
                sessionID: sessionID, file: file.identity, end: file.size, bytes: budget, start: start,
                records: scan.records, seamRecord: projection.firstSource ?? walk.chain.first,
                seamEntry: entries.first?.id, hasEarlierRecords: hasEarlier), contextUsage: contextUsage)
        }
    }

    func readEarlier(_ window: ClaudeTranscriptWindow, bytes: Int) throws -> ClaudeTranscriptRead? {
        var parsed: [String: JSONValue] = [:]
        return try readEarlier(window, bytes: bytes, parsed: &parsed)
    }

    func readEarlierTurns(_ window: ClaudeTranscriptWindow) throws -> ClaudeTranscriptRead? {
        var window = window
        var parsed: [String: JSONValue] = [:]
        while true {
            guard let read = try readEarlier(window, bytes: ClaudeTranscriptTail.budget(after: window.bytes),
                                             parsed: &parsed) else { return nil }
            if !read.entries.isEmpty || !read.window.hasEarlierRecords { return read }
            window = read.window
        }
    }

    private func readEarlier(_ window: ClaudeTranscriptWindow, bytes: Int,
                             parsed: inout [String: JSONValue]) throws -> ClaudeTranscriptRead? {
        let from: String?
        if let seam = window.seamRecord, let seamRecord = window.records[seam] {
            from = seamRecord.isCompaction ? seamRecord.logicalParent : seamRecord.parent
        } else if let partial = window.partialRecord, window.records[partial] != nil {
            from = partial
        } else {
            return try readNewest(sessionID: window.sessionID, bytes: bytes)
        }
        guard let path = try transcriptPath(sessionID: window.sessionID) else { return nil }
        guard let file = projectFiles.openRegularFile(path) else { throw sessionUnavailable() }
        guard file.identity == window.file, file.size >= window.end else { throw sessionUnavailable() }
        var scan = Scan()
        var start = window.start
        let budgetStart = max(0, window.end - Int64(bytes))
        if budgetStart < window.start {
            let (data, lineStart) = try file.lines(from: budgetStart, to: window.start)
            scan = try self.scan(data, at: lineStart, sessionID: window.sessionID)
            start = lineStart
        }
        let records = window.records.merging(scan.records) { later, _ in later }
        let walk = try Self.walk(from: from, in: records, crossesCompactions: true, stoppingAt: window.seamRecord,
                                 failure: unavailable())
        let hasEarlier = start > 0 && walk.missingParent != nil
        let ids = Self.restoringParallelToolResults(walk.chain, records: records, excluding: window.seamRecord)
        let chain = try ids.map { id in
            guard let record = records[id] else { throw sessionUnavailable() }
            if let value = scan.values[id], scan.records[id]?.offset == record.offset { return value }
            if let value = parsed[id] { return value }
            guard let value = try file.line(at: record.offset, length: record.length).flatMap(Self.parseLine) else {
                throw sessionUnavailable()
            }
            return value
        }
        parsed = Dictionary(zip(ids, chain)) { first, _ in first }
        let projection = projectChainDetailed(chain, sessionID: window.sessionID, wasTruncated: false,
                                              startsInsideConversation: hasEarlier,
                                              limit: TranscriptBuilder.maximumEntryLimit)
        let entries = projection.transcript.entries
        guard !hasEarlier || entries.contains(where: \.opensTurn) else {
            return ClaudeTranscriptRead(entries: [], window: ClaudeTranscriptWindow(
                sessionID: window.sessionID, file: window.file, end: window.end, bytes: bytes, start: start,
                records: records, seamRecord: window.seamRecord, seamEntry: window.seamEntry,
                partialRecord: window.partialRecord, partialEntry: window.partialEntry, hasEarlierRecords: true))
        }
        let seamRecord = entries.isEmpty ? window.seamRecord ?? walk.chain.first : projection.firstSource ?? walk.chain.first
        return ClaudeTranscriptRead(entries: entries, window: ClaudeTranscriptWindow(
            sessionID: window.sessionID, file: window.file, end: window.end, bytes: bytes, start: start,
            records: records, seamRecord: seamRecord, seamEntry: entries.first?.id ?? window.seamEntry,
            hasEarlierRecords: hasEarlier),
            replacesThrough: window.partialEntry)
    }

    func refreshConversation(sessionID: String, window: ClaudeTranscriptWindow?, shown: [TranscriptEntry],
                             keeping place: String?) throws -> ClaudeTranscriptRead? {
        guard var read = try readNewest(sessionID: sessionID, bytes: ClaudeTranscriptTail.initialBytes) else { return nil }
        func readFurtherBack() throws -> Bool {
            guard read.window.hasEarlierRecords, read.window.bytes < ClaudeTranscriptTail.placeBytes,
                  let earlier = try readEarlier(read.window, bytes: ClaudeTranscriptTail.budget(after: read.window.bytes))
            else { return false }
            read = ClaudeTranscriptRead(entries: earlier.applied(to: read.entries), window: earlier.window,
                                        contextUsage: read.contextUsage)
            return true
        }
        if let window, window.file == read.window.file, read.window.end >= window.end, read.window.hasEarlierRecords,
           !shown.isEmpty {
            repeat {
                if let spliced = ClaudeTranscriptWindow.splicing(read.entries, into: shown) {
                    return ClaudeTranscriptRead(entries: spliced, window: window, contextUsage: read.contextUsage)
                }
            } while try readFurtherBack()
        }
        while let place, !read.entries.contains(where: { $0.id.uuidString == place }), try readFurtherBack() {}
        while read.entries.count(where: \.opensTurn) < ConversationTurnWindow.initialTurnCount, try readFurtherBack() {}
        return read
    }

    func request(savedUnder uuid: String, sessionID: String) throws -> [TranscriptEntry]? {
        guard UUID(uuidString: uuid) != nil, let path = try transcriptPath(sessionID: sessionID),
              let loaded = try projectFiles.data(path, maximumBytes: ClaudeTranscriptTail.initialBytes, tail: true)
        else { return nil }
        let data = loaded.data
        guard let found = data.range(of: Data(#""uuid":"\#(uuid)""#.utf8)) else { return nil }
        let start = data[..<found.lowerBound].lastIndex(of: 10).map { data.index(after: $0) } ?? data.startIndex
        let end = data[found.upperBound...].firstIndex(of: 10) ?? data.endIndex
        guard let value = Self.parseLine(Data(data[start..<end])), value["uuid"]?.stringValue == uuid,
              value["type"]?.stringValue == "user",
              (value["sessionId"] ?? value["session_id"])?.stringValue?.lowercased() == sessionID.lowercased()
        else { return nil }
        return requestEntries(value, sessionID: sessionID)
    }

    func requestTexts(since date: Date, sessionID: String) throws -> [String] {
        guard let path = try transcriptPath(sessionID: sessionID),
              let loaded = try projectFiles.data(path, maximumBytes: ClaudeTranscriptTail.initialBytes, tail: true)
        else { return [] }
        let user = Data(#""type":"user""#.utf8)
        return loaded.data.split(separator: 10).compactMap { line -> String? in
            guard line.range(of: user) != nil, let value = Self.parseLine(Data(line)),
                  value["type"]?.stringValue == "user", value["isSidechain"]?.boolValue != true,
                  value["isMeta"]?.boolValue != true, !Self.isClaudesOwnNotice(value),
                  (value["sessionId"] ?? value["session_id"])?.stringValue?.lowercased() == sessionID.lowercased(),
                  let saved = value["timestamp"]?.stringValue.flatMap(Self.timestamp),
                  saved >= date.addingTimeInterval(-0.001) else { return nil }
            let content = value["message"]?["content"]
            if let text = content?.stringValue { return text }
            let blocks = content?.arrayValue ?? []
            guard blocks.contains(where: { ["text", "image", "document"].contains($0["type"]?.stringValue ?? "") })
            else { return nil }
            return blocks.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
                .joined(separator: "\n")
        }
    }

    func newestRequestClaudeSent(sessionID: String) throws -> [TranscriptEntry]? {
        guard let path = try transcriptPath(sessionID: sessionID),
              let loaded = try projectFiles.data(path, maximumBytes: ClaudeTranscriptTail.initialBytes, tail: true)
        else { return nil }
        let data = loaded.data
        var end = data.endIndex
        while end > data.startIndex {
            let start = data[..<end].lastIndex(of: 10).map { data.index(after: $0) } ?? data.startIndex
            defer { end = start > data.startIndex ? data.index(before: start) : data.startIndex }
            let line = data[start..<end]
            guard line.range(of: Data(#""type":"user""#.utf8)) != nil, let value = Self.parseLine(Data(line)),
                  value["type"]?.stringValue == "user", value["isSidechain"]?.boolValue != true,
                  (value["sessionId"] ?? value["session_id"])?.stringValue?.lowercased() == sessionID.lowercased()
            else { continue }
            let request = requestEntries(value, sessionID: sessionID)
            guard let opener = request.first else { continue }
            guard case let .user(text, _) = opener.content,
                  opener.origin == .scheduled || ClaudeTaskNotification.parse(text) != nil else { return nil }
            return request
        }
        return nil
    }

    func hasReply(to uuid: String, sessionID: String) throws -> Bool {
        guard UUID(uuidString: uuid) != nil, let path = try transcriptPath(sessionID: sessionID),
              let loaded = try projectFiles.data(path, maximumBytes: ClaudeTranscriptTail.initialBytes, tail: true)
        else { return false }
        guard let found = loaded.data.range(of: Data(#""uuid":"\#(uuid)""#.utf8)) else { return false }
        var descendants: Set<String> = [uuid.lowercased()]
        for line in loaded.data[found.upperBound...].split(separator: 10) {
            guard let value = Self.parseLine(Data(line)), let id = value["uuid"]?.stringValue,
                  let parent = value["parentUuid"]?.stringValue, descendants.contains(parent.lowercased()) else { continue }
            if value["type"]?.stringValue == "assistant" { return true }
            descendants.insert(id.lowercased())
        }
        return false
    }

    private func requestEntries(_ value: JSONValue, sessionID: String) -> [TranscriptEntry] {
        projectChainDetailed([value], sessionID: sessionID, wasTruncated: false,
                             startsInsideConversation: false, limit: 8)
            .transcript.entries.filter { if case .user = $0.content { true } else { false } }
    }

    func conversationPoints(sessionID: String) throws -> [ClaudeConversationPoint] {
        guard let (chain, truncated) = try mainChain(sessionID: sessionID) else { return [] }
        var previousAssistant: String?
        var points: [(Int, String, String, String?, Bool, [CodexUserInput]?, String)] = []
        for (index, value) in chain.enumerated() {
            guard value["isMeta"]?.boolValue != true, value["isSidechain"]?.boolValue != true,
                  value["isCompactSummary"]?.boolValue != true,
                  value["parent_tool_use_id"]?.stringValue?.isEmpty != false, !Self.isClaudesOwnNotice(value),
                  let uuid = value["uuid"]?.stringValue, UUID(uuidString: uuid) != nil else { continue }
            if value["type"]?.stringValue == "assistant" { previousAssistant = uuid; continue }
            guard value["type"]?.stringValue == "user" else { continue }
            let content = value["message"]?["content"]
            let blocks = content?.arrayValue ?? []
            guard content?.stringValue != nil || blocks.contains(where: {
                ["text", "image", "document"].contains($0["type"]?.stringValue ?? "")
            }) else { continue }
            let text = ClaudeHostNotice.stripped(content?.stringValue ?? blocks.compactMap {
                $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil
            }.joined(separator: "\n"))
            if ClaudeBashMessage.isOutputOnly(text) || ClaudeLocalCommand.parse(text) != nil { continue }
            var images: [CodexUserInput] = []
            var supported = true
            for block in blocks where block["type"]?.stringValue != "text" {
                guard block["type"]?.stringValue == "image", block["source"]?["type"]?.stringValue == "base64",
                      let mime = block["source"]?["media_type"]?.stringValue,
                      let data = block["source"]?["data"]?.stringValue,
                      let url = InlineImageInput.url(mimeType: mime, base64: data), images.count < 8 else {
                    supported = false; continue
                }
                images.append(.image(url, detail: .auto))
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let fingerprint = SHA256.hash(data: try encoder.encode(content ?? .null)).map { String(format: "%02x", $0) }.joined()
            points.append((index, uuid, text, previousAssistant,
                blocks.contains { $0["type"]?.stringValue != "text" }, supported ? images : nil, fingerprint))
        }
        return points.suffix(50).map { index, uuid, text, previous, attachments, images, fingerprint in
            ClaudeConversationPoint(id: uuid, text: text, previousAssistantID: previous, hasAttachments: attachments,
                precedingEntries: uuid == points.last?.1
                    ? projectChain(Array(chain.prefix(index)), sessionID: sessionID, wasTruncated: truncated).entries : [],
                imageInputs: images, inputFingerprint: fingerprint)
        }
    }

    private func mainChain(sessionID: String) throws -> ([JSONValue], Bool)? {
        try mainChainRead(sessionID: sessionID).map { ($0.chain, $0.truncated) }
    }

    private struct ChainRead {
        let chain: [JSONValue]
        let truncated: Bool
        let startsInsideConversation: Bool
    }

    private func mainChainRead(sessionID: String, crossesCompactions: Bool = false) throws -> ChainRead? {
        guard let path = try transcriptPath(sessionID: sessionID) else { return nil }
        guard let loaded = try projectFiles.data(path, maximumBytes: maximumBytes, tail: true) else {
            throw sessionUnavailable()
        }
        let active = try walkActiveChain(loaded.data, sessionID: sessionID, truncated: loaded.truncated,
                                         crossesCompactions: crossesCompactions, maximumLines: nil)
        return ChainRead(chain: active.chain, truncated: active.wasTruncated,
                         startsInsideConversation: loaded.truncated && active.parentIsBeforeData)
    }

    func recordsNamingSessionJobs(sessionID: String) throws -> [JSONValue] {
        guard let path = try transcriptPath(sessionID: sessionID) else { return [] }
        var budget = maximumBytes
        while true {
            guard let loaded = try projectFiles.data(path, maximumBytes: budget, tail: true) else {
                throw sessionUnavailable()
            }
            guard ClaudeSessionJobs.markers.contains(where: { loaded.data.range(of: $0) != nil }) else { return [] }
            let active = try walkActiveChain(loaded.data, sessionID: sessionID, truncated: loaded.truncated,
                                             maximumLines: nil, keeping: ClaudeSessionJobs.reads)
            guard loaded.truncated, active.parentIsBeforeData, budget < Self.resumedReadLimit else { return active.chain }
            budget = Self.resumedReadLimit
        }
    }

    static let resumedReadLimit = 64 * 1_048_576

    func hasSavedTranscript(sessionID: String) throws -> Bool {
        try transcriptPath(sessionID: sessionID) != nil
    }

    func transcriptFileState(sessionID: String, workspaceURL: URL) -> ClaudeTranscriptFileState {
        guard UUID(uuidString: sessionID) != nil else { return .uncertain }
        let files = projectFiles
        let lowerName = "\(sessionID.lowercased()).jsonl"
        let directFolders = Array(Set([
            ClaudeConversationCatalog.projectFolderName(for: workspaceURL.resolvingSymlinksInPath()),
            ClaudeConversationCatalog.projectFolderName(for: workspaceURL)
        ]))
        for folder in directFolders {
            if files.isRegularFile([folder, lowerName]) { return .present }
        }
        do {
            var found = 0
            for directory in try files.directories([], limit: 512) {
                for name in try files.names([directory], limit: 4_096)
                    where name.lowercased() == lowerName {
                    guard files.isRegularFile([directory, name]) else { return .uncertain }
                    found += 1
                    if found > 1 { return .uncertain }
                }
            }
            return found == 1 ? .present : .absent
        } catch {
            return .uncertain
        }
    }

    private func transcriptPath(sessionID: String) throws -> [String]? {
        guard UUID(uuidString: sessionID) != nil else { throw sessionUnavailable() }
        let files = projectFiles
        var candidates: [[String]] = []
        for directory in try files.directories([], limit: 512) {
            let project = [directory]
            for name in try files.names(project, limit: 4_096)
                where name.lowercased() == "\(sessionID.lowercased()).jsonl" {
                let path = project + [name]
                guard files.isRegularFile(path) else { throw sessionUnavailable() }
                candidates.append(path)
            }
        }
        guard candidates.count <= 1 else { throw sessionUnavailable() }
        return candidates.first
    }

    private var projectFiles: ScopedFiles {
        ScopedFiles(root: configDirectory.appending(path: "projects", directoryHint: .isDirectory)
            .resolvingSymlinksInPath())
    }

    static func configDirectory(
        connection: ProviderConnection?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        workspaceURL: URL = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory),
        lookup: ExecutableLookup = .current
    ) -> URL {
        configDirectories(connection: connection, environment: environment, homeURL: homeURL, lookup: lookup)(workspaceURL)
    }

    static func configDirectories(connection: ProviderConnection?, environment: [String: String], homeURL: URL,
                                  lookup: ExecutableLookup = .current) -> (_ workspaceURL: URL) -> URL {
        let rules: PathRules = lookup.isWindows ? .windows : .posix
        let values = environment.merging(connection?.environment ?? [:]) { _, new in new }
        if let path = lookup.value(of: "CLAUDE_CONFIG_DIR", in: values), !path.isEmpty {
            guard rules.isAbsolute(path) else {
                return { rules.url(for: path, in: $0, directoryHint: .isDirectory).standardizedFileURL }
            }
            let chosen = URL(filePath: path, directoryHint: .isDirectory)
            return { _ in chosen }
        }
        let home = lookup.homePath(in: values).flatMap {
            rules.isAbsolute($0) ? URL(filePath: $0, directoryHint: .isDirectory) : nil
        } ?? homeURL
        let usual = home.appending(path: ".claude", directoryHint: .isDirectory)
        return { _ in usual }
    }

    static func timestamp(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    func read(parentSessionID: String, reference: HarnessSubtaskReference) throws -> HarnessSubtaskTranscript {
        guard UUID(uuidString: parentSessionID) != nil, reference.hasConversation else { throw unavailable() }
        let files = projectFiles
        let projects = try files.directories([], limit: 512)
        var parents: [[String]] = []
        for project in projects {
            let path = [project, "\(parentSessionID).jsonl"]
            if files.isRegularFile(path) { parents.append([project, parentSessionID]) }
        }
        guard parents.count <= 1 else { throw unavailable() }
        guard let parent = parents.first else { return empty() }

        var pending: [([String], Int)] = [(parent + ["subagents"], 0)]
        var candidates: [[String]] = []
        var visited = 0
        while let (directory, depth) = pending.popLast() {
            visited += 1
            guard visited <= 128, depth <= 8 else { throw unavailable() }
            for name in try files.names(directory, limit: 1_024) {
                let path = directory + [name]
                if files.isDirectory(path) { pending.append((path, depth + 1)); continue }
                guard name.hasPrefix("agent-"), name.hasSuffix(".jsonl"), files.isRegularFile(path) else { continue }
                let agentID = String(name.dropFirst(6).dropLast(6))
                guard Self.safeID(agentID) else { continue }
                let metadataPath = directory + [String(name.dropLast(6)) + ".meta.json"]
                let metadata = try files.data(metadataPath, maximumBytes: 65_536, tail: false)
                    .flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0.data) }
                let matches: Bool
                if let expected = reference.agentID {
                    matches = Self.safeID(expected) && agentID == expected
                } else if let toolID = reference.toolUseID {
                    matches = metadata?["toolUseId"]?.stringValue == toolID
                } else {
                    matches = reference.taskType == "local_agent" && reference.taskID == agentID
                }
                if matches { candidates.append(path) }
            }
        }
        guard candidates.count <= 1 else { throw unavailable() }
        guard let path = candidates.first,
              let loaded = try files.data(path, maximumBytes: maximumBytes, tail: true) else { return empty() }
        return try project(loaded.data, parentSessionID: parentSessionID, truncated: loaded.truncated)
    }

    func project(_ data: Data, parentSessionID: String, truncated: Bool = false) throws -> HarnessSubtaskTranscript {
        let (chain, wasTruncated) = try activeChain(data, sessionID: parentSessionID, truncated: truncated)
        return projectChain(chain, sessionID: parentSessionID, wasTruncated: wasTruncated)
    }

    private func activeChain(_ data: Data, sessionID: String, truncated: Bool) throws -> ([JSONValue], Bool) {
        let active = try walkActiveChain(data, sessionID: sessionID, truncated: truncated)
        return (active.chain, active.wasTruncated)
    }

    private func walkActiveChain(_ data: Data, sessionID: String, truncated: Bool, crossesCompactions: Bool = false,
                                 maximumLines: Int? = 20_000, keeping: (JSONValue) -> Bool = { _ in true }) throws
        -> (chain: [JSONValue], wasTruncated: Bool, parentIsBeforeData: Bool) {
        let scan = try self.scan(data, at: 0, sessionID: sessionID, maximumLines: maximumLines, keeping: keeping)
        let walk = try Self.walk(from: scan.leaf, in: scan.records, crossesCompactions: crossesCompactions,
                                 failure: unavailable())
        let chain = Self.restoringParallelToolResults(walk.chain, records: scan.records).compactMap { scan.values[$0] }
        return (chain, truncated || walk.passedCompaction || walk.missingParent != nil, walk.missingParent != nil)
    }

    private struct Scan {
        var records: [String: ClaudeTranscriptWindow.Record] = [:]
        var values: [String: JSONValue] = [:]
        var leaf: String?
    }

    private func scan(_ data: Data, at offset: Int64, sessionID: String, maximumLines: Int? = nil,
                      keeping: (JSONValue) -> Bool = { _ in true }) throws -> Scan {
        var scan = Scan()
        var lines = 0
        let session = sessionID.lowercased()
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var lineStart = 0
            while lineStart < buffer.count {
                let lineEnd = memchr(base + lineStart, 10, buffer.count - lineStart)
                    .map { base.distance(to: UnsafeRawPointer($0)) } ?? buffer.count
                defer { lineStart = lineEnd + 1 }
                guard lineEnd > lineStart else { continue }
                lines += 1
                if let maximumLines, lines > maximumLines { throw unavailable() }
                guard let value = Self.parseLine(Data(buffer[lineStart..<lineEnd])),
                      let id = value["uuid"]?.stringValue else { continue }
                let type = value["type"]?.stringValue
                if type == "user" || type == "assistant" || ClaudeLocalCommand.isSavedCompactionFailure(value) {
                    guard let recordSessionID = value["sessionId"]?.stringValue ?? value["session_id"]?.stringValue,
                          recordSessionID.lowercased() == session else { throw unavailable() }
                    if value["isMeta"]?.boolValue != true { scan.leaf = id }
                }
                scan.records[id] = Self.record(value, offset: offset + Int64(lineStart), length: lineEnd - lineStart)
                scan.values[id] = keeping(value) ? value : nil
            }
        }
        return scan
    }

    static func parseLine(_ data: Data) -> JSONValue? {
        let value = autoreleasepool { () -> JSONValue? in
            guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
                return nil
            }
            return JSONValue(foundation: object)
        }
        return value ?? (try? JSONDecoder().decode(JSONValue.self, from: data))
    }

    private static func record(_ value: JSONValue, offset: Int64, length: Int) -> ClaudeTranscriptWindow.Record {
        let blocks = value["message"]?["content"]?.arrayValue ?? []
        var toolUses: [String] = []
        var toolResults: [String] = []
        for block in blocks {
            if block["type"]?.stringValue == "tool_use", let id = block["id"]?.stringValue {
                toolUses.append(id)
            } else if block["type"]?.stringValue == "tool_result", let id = block["tool_use_id"]?.stringValue {
                toolResults.append(id)
            }
        }
        return ClaudeTranscriptWindow.Record(
            offset: offset, length: length, parent: value["parentUuid"]?.stringValue,
            logicalParent: value["logicalParentUuid"]?.stringValue, type: value["type"]?.stringValue,
            isMeta: value["isMeta"]?.boolValue == true, isSidechain: value["isSidechain"]?.boolValue == true,
            isCompaction: value["subtype"]?.stringValue == "compact_boundary",
            toolUses: toolUses, toolResults: toolResults,
            isOnlyToolResults: !blocks.isEmpty && toolResults.count == blocks.count)
    }

    private struct Walk {
        var chain: [String] = []
        var missingParent: String?
        var passedCompaction = false
    }

    private static func walk(from cursor: String?, in records: [String: ClaudeTranscriptWindow.Record],
                             crossesCompactions: Bool, stoppingAt stop: String? = nil,
                             failure: @autoclosure () -> Error) throws -> Walk {
        var walk = Walk()
        var seen: Set<String> = stop.map { [$0] } ?? []
        var cursor = cursor
        while let id = cursor {
            guard seen.insert(id).inserted else { throw failure() }
            guard let record = records[id] else { walk.missingParent = id; break }
            walk.chain.append(id)
            if record.isCompaction {
                walk.passedCompaction = true
                cursor = crossesCompactions ? record.logicalParent : record.parent
            } else {
                cursor = record.parent
            }
        }
        walk.chain.reverse()
        return walk
    }

    private static func restoringParallelToolResults(
        _ chain: [String], records: [String: ClaudeTranscriptWindow.Record], excluding excluded: String? = nil
    ) -> [String] {
        var positions: [String: Int] = [:]
        var calls: Set<String> = []
        var answered: Set<String> = []
        for (index, id) in chain.enumerated() {
            positions[id] = index
            guard let record = records[id] else { continue }
            calls.formUnion(record.toolUses)
            answered.formUnion(record.toolResults)
        }
        guard !calls.isEmpty else { return chain }
        let candidates = records.filter { id, record in
            positions[id] == nil && id != excluded && record.isOnlyToolResults
                && record.parent.flatMap { positions[$0] } != nil
        }.sorted { $0.value.offset < $1.value.offset }
        var restored: [Int: [String]] = [:]
        for (id, record) in candidates {
            guard record.type == "user", !record.isMeta, !record.isSidechain,
                  let index = record.parent.flatMap({ positions[$0] }),
                  records[chain[index]]?.type == "assistant" else { continue }
            let results = record.toolResults
            guard Set(results).count == results.count,
                  results.allSatisfy({ calls.contains($0) && !answered.contains($0) }) else { continue }
            answered.formUnion(results)
            restored[index, default: []].append(id)
        }
        guard !restored.isEmpty else { return chain }
        return chain.enumerated().flatMap { index, id in [id] + (restored[index] ?? []) }
    }

    private func projectChain(_ chain: [JSONValue], sessionID: String, wasTruncated: Bool,
                              startsInsideConversation: Bool = false) -> HarnessSubtaskTranscript {
        projectChainDetailed(chain, sessionID: sessionID, wasTruncated: wasTruncated,
                             startsInsideConversation: startsInsideConversation, limit: maximumEntries).transcript
    }

    private struct ChainProjection {
        let transcript: HarnessSubtaskTranscript
        let firstSource: String?
        var leadingPartEnd: UUID? = nil
        var firstTurnSource: String? = nil
    }

    private func projectChainDetailed(_ chain: [JSONValue], sessionID: String, wasTruncated: Bool,
                                      startsInsideConversation: Bool, limit: Int,
                                      keepsLeadingPart: Bool = false) -> ChainProjection {
        var builder = TranscriptBuilder(limit: limit)
        var projection = ClaudeSessionProjection()
        var identities: [UUID: (id: UUID, createdAt: Date, source: String)] = [:]
        var count = 0
        func added(after lastID: UUID?) -> ArraySlice<TranscriptEntry> {
            guard let lastID, let index = builder.entries.lastIndex(where: { $0.id == lastID }) else {
                return builder.entries[...]
            }
            return builder.entries[(index + 1)...]
        }
        func record(_ added: ArraySlice<TranscriptEntry>, from value: JSONValue) {
            let sourceID = value["uuid"]?.stringValue ?? ""
            let timestamp = value["timestamp"]?.stringValue.flatMap(Self.timestamp)
                ?? TranscriptEntry.unrecordedTime
            for (index, entry) in added.enumerated() {
                let bytes = Array(SHA256.hash(data: Data("\(sessionID)|\(sourceID)|\(index)".utf8)).prefix(16))
                let stableID = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
                    bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
                identities[entry.id] = (stableID, timestamp, sourceID)
            }
        }
        var heldCompaction: JSONValue?
        func showHeldCompaction() {
            guard let held = heldCompaction else { return }
            heldCompaction = nil
            let lastID = builder.entries.last?.id
            let whileIdle = held["uuid"]?.stringValue.map(idleCompactions.contains) == true
            for payload in projection.payloads(from: held) {
                guard whileIdle, case var .contextCompaction(compaction) = payload else { builder.apply(payload); continue }
                compaction.whileIdle = true
                builder.apply(.contextCompaction(compaction))
            }
            record(added(after: lastID), from: held)
        }
        var dropsCommandOutput = false
        let resultsEndedByStops = Self.resultsEndedByStops(in: chain)
        for (index, value) in chain.enumerated() {
            if heldCompaction != nil, !Self.followsItsCompaction(value) { showHeldCompaction() }
            if Self.isPersonStopNote(value) {
                builder.markTurnStopped(at: value["timestamp"]?.stringValue.flatMap(Self.timestamp) ?? .distantPast)
                continue
            }
            if value["type"]?.stringValue == "attachment", let text = Self.messageReadIntoTurn(value["attachment"]) {
                let lastID = builder.entries.last?.id
                builder.appendUser(text, joinsRunningTurn: true)
                record(added(after: lastID), from: value)
                continue
            }
            if let text = ClaudeScheduledPrompt.text(of: value) {
                count += 1
                let lastID = builder.entries.last?.id
                builder.appendUser(text, origin: .scheduled)
                record(added(after: lastID), from: value)
                continue
            }
            if let notice = Self.backgroundTaskNotice(value) {
                count += 1
                let lastID = builder.entries.last?.id
                builder.appendUser(notice)
                record(added(after: lastID), from: value)
                continue
            }
            if let message = Self.relayedTaskMessage(value) {
                count += 1
                let lastID = builder.entries.last?.id
                builder.appendUser(message)
                record(added(after: lastID), from: value)
                continue
            }
            if var failure = ClaudeLocalCommand.savedCompactionFailure(in: value) {
                if let id = failure.providerID, idleCompactions.contains(id) { failure.whileIdle = true }
                let lastID = builder.entries.last?.id
                builder.apply(.contextCompaction(failure))
                record(added(after: lastID), from: value)
                count += 1
                continue
            }
            let isCompaction = value["type"]?.stringValue == "system"
                && value["subtype"]?.stringValue == "compact_boundary"
            guard value["isMeta"]?.boolValue != true, value["isCompactSummary"]?.boolValue != true,
                  value["isVisibleInTranscriptOnly"]?.boolValue != true, !Self.isClaudesOwnNotice(value),
                  let type = value["type"]?.stringValue, ["user", "assistant"].contains(type) || isCompaction
            else { continue }
            count += 1
            let lastID = builder.entries.last?.id
            let dropsOutput = dropsCommandOutput
            dropsCommandOutput = false
            if type == "user" {
                let content = value["message"]?["content"]
                let text = ClaudeHostNotice.stripped(content?.stringValue ?? content?.arrayValue?.compactMap {
                    $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil
                }.joined(separator: "\n") ?? "")
                let images = (content?.arrayValue ?? []).compactMap { block -> TranscriptImageAttachment? in
                    guard block["type"]?.stringValue == "image" else { return nil }
                    let source = block["source"]
                    guard source?["type"]?.stringValue == "base64", let mimeType = source?["media_type"]?.stringValue,
                          let data = source?["data"]?.stringValue else { return TranscriptImageAttachment(url: nil, name: nil) }
                    return TranscriptImageAttachment(url: InlineImageInput.url(mimeType: mimeType, base64: data), name: nil)
                }
                if images.isEmpty, let command = ClaudeLocalCommand.parse(text) {
                    switch command {
                    case let .request(line):
                        let isIdle = heldCompaction?["uuid"]?.stringValue.map(idleCompactions.contains) == true
                        if isIdle { builder.appendUser("", origin: .provider) } else { builder.appendUser(line) }
                        if heldCompaction != nil {
                            record(added(after: lastID), from: value)
                            showHeldCompaction()
                            dropsCommandOutput = isIdle
                            continue
                        }
                    case let .output(output):
                        guard !dropsOutput, !output.isEmpty, let uuid = value["uuid"]?.stringValue else { continue }
                        let printed = JSONValue.object(["type": .string("system"), "subtype": .string("local_command_output"),
                                                        "content": .string(output), "uuid": .string(uuid)])
                        for payload in projection.payloads(from: printed) { builder.apply(payload) }
                        record(added(after: lastID), from: value)
                        continue
                    }
                } else if images.isEmpty, let last = builder.entries.last, case let .user(previous, nil) = last.content,
                   let joined = ClaudeBashMessage.joining(input: previous, output: text) {
                    builder.replaceUserText(of: last.id, with: joined)
                } else if !text.isEmpty || !images.isEmpty {
                    builder.appendUser(text, images: images)
                }
            }
            if let notice = ClaudeSessionProjection.errorNotice(in: value) {
                builder.apply(.error(message: notice, recoverable: true))
                record(added(after: lastID), from: value)
                continue
            }
            guard case var .object(object) = value else { continue }
            object["parent_tool_use_id"] = .null
            if let typed = object["toolUseResult"] { object["tool_use_result"] = typed }
            if isCompaction, let saved = object["compactMetadata"] {
                object["compact_metadata"] = .object(["pre_tokens": saved["preTokens"] ?? .null,
                                                      "post_tokens": saved["postTokens"] ?? .null])
            }
            if isCompaction {
                heldCompaction = .object(object)
                continue
            }
            let endedByStop = resultsEndedByStops.contains(index)
            for payload in projection.payloads(from: .object(object)) {
                builder.apply(endedByStop ? ClaudeProtocol.endedByStop(payload) : payload)
            }
            record(added(after: lastID), from: value)
        }
        showHeldCompaction()
        builder.apply(.turnCompleted)
        var entries = builder.entries.suffix(limit).map { entry in
            let identity = identities[entry.id]
            return TranscriptEntry(id: identity?.id ?? entry.id,
                createdAt: identity?.createdAt ?? entry.createdAt, content: entry.content,
                joinsRunningTurn: entry.joinsRunningTurn, origin: entry.origin, isProgressUpdate: entry.isProgressUpdate,
                turnStoppedAt: entry.turnStoppedAt)
        }
        var sources: [UUID: String] = [:]
        for identity in identities.values { sources[identity.id] = identity.source }
        let hasEarlierRecords = startsInsideConversation && builder.entries.count < limit
        var leadingPartEnd: UUID?
        var firstTurnSource: String?
        if hasEarlierRecords, let request = entries.firstIndex(where: \.opensTurn), request > 0 {
            if keepsLeadingPart {
                leadingPartEnd = entries[request - 1].id
                firstTurnSource = sources[entries[request].id]
            } else {
                entries.removeFirst(request)
            }
        }
        return ChainProjection(
            transcript: HarnessSubtaskTranscript(entries: entries,
                isTruncated: wasTruncated || count >= limit || builder.entries.count >= limit,
                hasEarlierRecords: hasEarlierRecords),
            firstSource: entries.first.flatMap { sources[$0.id] },
            leadingPartEnd: leadingPartEnd, firstTurnSource: firstTurnSource)
    }

    static func followsItsCompaction(_ value: JSONValue) -> Bool {
        if relayedTaskMessage(value) != nil { return false }
        if value["isMeta"]?.boolValue == true || value["isCompactSummary"]?.boolValue == true
            || value["isVisibleInTranscriptOnly"]?.boolValue == true { return true }
        guard value["type"]?.stringValue == "user" else { return false }
        let content = value["message"]?["content"]
        let text = content?.stringValue ?? content?.arrayValue?.compactMap {
            $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil
        }.joined(separator: "\n") ?? ""
        guard case let .request(line)? = ClaudeLocalCommand.parse(ClaudeHostNotice.stripped(text)) else { return false }
        return line == ClaudeLocalCommand.compactName || line.hasPrefix(ClaudeLocalCommand.compactName + " ")
    }

    static func backgroundTaskNotice(_ value: JSONValue) -> String? {
        guard value["type"]?.stringValue == "user",
              value["origin"]?["kind"]?.stringValue == "task-notification",
              value["isSidechain"]?.boolValue != true else { return nil }
        let content = value["message"]?["content"]
        let text = content?.stringValue ?? content?.arrayValue?.compactMap {
            $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil
        }.joined(separator: "\n")
        guard let text, ClaudeTaskNotification.parse(text) != nil else { return nil }
        return text
    }

    static let nonUserSourceFraming = "[MESSAGE FROM NON-USER SOURCE - NOT USER INPUT]\n"

    static func relayedTaskMessage(_ value: JSONValue) -> String? {
        guard value["type"]?.stringValue == "user", value["isSidechain"]?.boolValue != true,
              value["origin"]?["kind"]?.stringValue == "unclassified" else { return nil }
        let content = value["message"]?["content"]
        var text = content?.stringValue ?? content?.arrayValue?.compactMap {
            $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil
        }.joined(separator: "\n") ?? ""
        if text.hasPrefix(nonUserSourceFraming) { text.removeFirst(nonUserSourceFraming.count) }
        return TaskMessage.parse(text) != nil ? text : nil
    }

    static func isClaudesOwnNotice(_ value: JSONValue) -> Bool {
        guard value["type"]?.stringValue == "user" else { return false }
        let origin = value["origin"]?["kind"]?.stringValue
        if origin == "task-notification" { return true }
        guard origin == nil || origin == RestartContinuation.claudeOrigin else { return false }
        let content = value["message"]?["content"]
        let text = content?.stringValue ?? content?.arrayValue?.compactMap {
            $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil
        }.joined(separator: "\n")
        if let text, ClaudeHostNotice.isOnlyNotice(text),
           !(content?.arrayValue ?? []).contains(where: { $0["type"]?.stringValue != "text" }) {
            return true
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == RestartContinuation.claudeAfterConnection { return origin == RestartContinuation.claudeOrigin }
        return trimmed == RestartContinuation.claudeText || trimmed == RestartContinuation.claudeAfterSleep
            || trimmed.map(interruptionNotes.contains) == true
    }

    static let interruptionNotes: Set<String> = ["[Request interrupted by user]", toolUseInterruptionNote]
    static let toolUseInterruptionNote = "[Request interrupted by user for tool use]"

    static func isPersonStopNote(_ value: JSONValue) -> Bool {
        interruptionNote(value) != nil && value["interruptedByShutdown"]?.boolValue != true
    }

    private static func interruptionNote(_ value: JSONValue) -> String? {
        guard value["type"]?.stringValue == "user", value["origin"]?["kind"]?.stringValue == nil else { return nil }
        let content = value["message"]?["content"]
        let text = content?.stringValue ?? content?.arrayValue?.compactMap {
            $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil
        }.joined(separator: "\n")
        return text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap {
            interruptionNotes.contains($0) ? $0 : nil
        }
    }

    static func resultsEndedByStops(in chain: [JSONValue]) -> Set<Int> {
        var ended: Set<Int> = []
        for (index, value) in chain.enumerated()
        where isPersonStopNote(value) && interruptionNote(value) == toolUseInterruptionNote {
            var earlier = index - 1
            while earlier >= 0 {
                let record = chain[earlier]
                if record["type"]?.stringValue == "assistant" { break }
                if record["type"]?.stringValue == "user" {
                    let blocks = record["message"]?["content"]?.arrayValue ?? []
                    guard !blocks.isEmpty, blocks.allSatisfy({ $0["type"]?.stringValue == "tool_result" }) else { break }
                    ended.insert(earlier)
                }
                earlier -= 1
            }
        }
        return ended
    }

    static func messageReadIntoTurn(_ attachment: JSONValue?) -> String? {
        guard let attachment, attachment["type"]?.stringValue == "queued_command",
              (attachment["commandMode"]?.stringValue ?? "prompt") == "prompt",
              (attachment["forwardedIntent"] ?? .null) == .null else { return nil }
        let prompt = attachment["prompt"]
        let text = prompt?.stringValue ?? prompt?.arrayValue?.compactMap {
            $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil
        }.joined(separator: "\n") ?? ""
        guard !text.isEmpty else { return nil }
        switch attachment["origin"]?["kind"]?.stringValue ?? "human" {
        case "human": return text
        case "unclassified": return TaskMessage.parse(text) != nil ? text : nil
        default: return nil
        }
    }

    private func empty() -> HarnessSubtaskTranscript { .init(entries: [], isTruncated: false) }
    private func sessionUnavailable() -> HarnessAdapterError {
        .capabilityUnavailable(L10n.string("The saved conversation cannot be forked."))
    }
    static func noReply() -> HarnessAdapterError {
        .capabilityUnavailable(L10n.string("Claude has not replied yet. Try again after its first reply."))
    }
    private static func isReply(_ value: JSONValue) -> Bool {
        guard let blocks = value["message"]?["content"]?.arrayValue else {
            return value["message"]?["content"]?.stringValue != nil
        }
        return blocks.contains { $0["type"]?.stringValue == "text" }
            && !blocks.contains { $0["type"]?.stringValue == "tool_use" }
    }
    private func unavailable() -> HarnessAdapterError {
        .capabilityUnavailable(L10n.string("The child conversation could not be read."))
    }
    static func safeID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 200 && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }
}

extension ClaudeSubagentTranscriptReader {
    func pullRequestLinkScan(sessionID: String, previous: ClaudePullRequestLinkScan?) throws -> ClaudePullRequestLinkScan? {
        let files = projectFiles
        if let previous, let path = previous.path,
           path.last?.lowercased() == "\(sessionID.lowercased()).jsonl",
           let file = files.openRegularFile(path),
           ClaudePullRequestLinkScan.FileIdentity(device: file.identity.device, inode: file.identity.inode) == previous.file {
            return try scanLink(in: file, at: path, previous: previous)
        }
        guard let path = try transcriptPath(sessionID: sessionID),
              let file = files.openRegularFile(path) else { return nil }
        return try scanLink(in: file, at: path, previous: previous)
    }

    private func scanLink(in file: OpenFile, at path: [String],
                          previous: ClaudePullRequestLinkScan?) throws -> ClaudePullRequestLinkScan {
        let identity = ClaudePullRequestLinkScan.FileIdentity(device: file.identity.device, inode: file.identity.inode)
        if let previous, previous.file == identity, previous.scannedThrough == file.size {
            var unchanged = previous
            unchanged.path = path
            return unchanged
        }
        var scan = try ClaudePullRequestLinkScanner.scan(file: identity, size: file.size, previous: previous) { offset, count in
            try file.read(count, at: offset)
        }
        scan.path = path
        return scan
    }
}

extension ClaudeSubagentTranscriptReader {
    func fileTouchScan(sessionID: String, previous: FileTouches) throws -> FileTouches? {
        let files = projectFiles
        let cursor = previous.claudeScan.flatMap { $0.providerSessionID == sessionID ? $0 : nil }
        var found: (path: [String], file: OpenFile)?
        if let cursor, let path = cursor.path, path.last?.lowercased() == "\(sessionID.lowercased()).jsonl",
           let file = files.openRegularFile(path),
           file.identity.device == cursor.device, file.identity.inode == cursor.inode {
            found = (path, file)
        } else if let path = try transcriptPath(sessionID: sessionID), let file = files.openRegularFile(path) {
            found = (path, file)
        }
        guard let (path, file) = found else { return nil }
        if let cursor, cursor.device == file.identity.device, cursor.inode == file.identity.inode,
           cursor.offset == file.size, cursor.path == path {
            return previous
        }
        var touches = try ClaudeFileTouchScanner.scan(
            providerSessionID: sessionID, device: file.identity.device, inode: file.identity.inode,
            size: file.size, previous: previous
        ) { offset, count in
            try file.read(count, at: offset)
        }
        touches.claudeScan?.path = path
        return touches
    }
}

extension JSONValue {
    init?(foundation value: Any) {
        switch value {
        case let string as NSString:
            self = .string(Self.swiftString(string))
        case let dictionary as NSDictionary:
            var object: [String: JSONValue] = Dictionary(minimumCapacity: dictionary.count)
            for (key, element) in dictionary {
                guard let key = key as? String, let element = JSONValue(foundation: element) else { return nil }
                object[key] = element
            }
            self = .object(object)
        case let array as NSArray:
            var values: [JSONValue] = []
            values.reserveCapacity(array.count)
            for element in array {
                guard let element = JSONValue(foundation: element) else { return nil }
                values.append(element)
            }
            self = .array(values)
        case let number as NSNumber:
            if number.isJSONBoolean {
                self = .bool(number.boolValue)
            } else if !(number is NSDecimalNumber), !number.isJSONFloat {
                self = .integer(number.int64Value)
            } else {
                self = .number(number.doubleValue)
            }
        case is NSNull:
            self = .null
        default:
            return nil
        }
    }

    private static func swiftString(_ string: NSString) -> String {
        #if canImport(Darwin)
        let text = string as CFString
        let range = CFRange(location: 0, length: CFStringGetLength(text))
        let utf8 = CFStringBuiltInEncodings.UTF8.rawValue
        var count: CFIndex = 0
        guard CFStringGetBytes(text, range, utf8, 0, false, nil, 0, &count) == range.length else {
            return string as String
        }
        return String(unsafeUninitializedCapacity: count) { buffer in
            CFStringGetBytes(text, range, utf8, 0, false, buffer.baseAddress, count, nil)
            return count
        }
        #else
        return string as String
        #endif
    }
}
