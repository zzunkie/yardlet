import Foundation
import Observation
import YardletRemote

struct PersonalAgentOutput: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case messageFile(PersonalAgentAttachment)
        case remoteFile(PersonalAgentRemoteFile, isImage: Bool)
        case link(URL)
    }

    enum Source: Equatable, Sendable {
        case message(id: String)
        case task(threadID: String, turnID: String, itemID: String)
    }

    let id: String
    let title: String
    let kind: Kind
    let source: Source
    let producedAt: Date?
}

struct PersonalAgentRemoteFile: Equatable, Sendable {
    let path: String
    let threadID: String
    let environmentID: String?

    var name: String { PersonalAgentOutputScan.names(of: path).last ?? path }
}

enum PersonalAgentOutputEnvironment: Equatable, Sendable {
    case computer(id: String, cwd: String?)
    case unavailable
    case parents

    init(thread raw: JSONValue) {
        guard let value = raw["environments"], value != .null else { self = .parents; return }
        guard case let .array(list) = value, let first = list.first else { self = .unavailable; return }
        let id = first["environmentId"]?.stringValue
        if id == "managed" || (id == nil && first["environmentConfigId"]?.stringValue != nil) {
            guard case let .array(connected)? = raw["connectedEnvironmentIds"], connected.count == 1,
                  let only = connected[0].stringValue, !only.isEmpty else { self = .unavailable; return }
            self = .computer(id: only, cwd: nil)
            return
        }
        guard let id, !id.isEmpty else { self = .unavailable; return }
        let cwd = first["cwd"]?.stringValue.flatMap { PersonalAgentOutputScan.resolve($0, cwd: nil) }
        self = .computer(id: id, cwd: cwd)
    }

    static func parent(of raw: JSONValue) -> String? {
        if let explicit = raw["parentThreadId"]?.stringValue, !explicit.isEmpty { return explicit }
        return raw["source"]?["subAgent"]?["thread_spawn"]?["parent_thread_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }
}

enum PersonalAgentOutputScan {
    static func outputs(of turn: CodexTurnState, items: [CodexItemState], threadID: String,
                        environment: PersonalAgentOutputEnvironment) -> [PersonalAgentOutput] {
        let computer: (id: String, cwd: String?)? = if case let .computer(id, cwd) = environment { (id, cwd) } else { nil }
        let turnTime = turn.completedAt
        var outputs: [PersonalAgentOutput] = []
        func file(_ raw: String, title: String?, item: CodexItemState, isImage: Bool) {
            guard let path = resolve(raw, cwd: computer?.cwd) else { return }
            let remote = PersonalAgentRemoteFile(path: path, threadID: threadID, environmentID: computer?.id)
            let filesystem = computer.map { "environment:" + $0.id } ?? "thread:" + threadID
            outputs.append(.init(id: "path:" + filesystem + "\u{0}" + path, title: title ?? remote.name,
                                 kind: .remoteFile(remote, isImage: isImage),
                                 source: .task(threadID: threadID, turnID: turn.id, itemID: item.id),
                                 producedAt: item.completedAt ?? turnTime))
        }
        let answers: [(CodexItemState, [PersonalAgentPresentedReferences.PresentedReference])] = turn.status != .completed ? [] :
            items.compactMap { item in
                guard item.raw["type"]?.stringValue == "agentMessage", item.raw["phase"]?.stringValue != "commentary",
                      let text = item.raw["text"]?.stringValue else { return nil }
                return (item, PersonalAgentPresentedReferences.references(text))
            }
        var sources = Set<String>()
        for case let .citation(citation, "source"?, nil) in answers.flatMap(\.1) where citation.target == .file {
            if let path = resolve(citation.path, cwd: computer?.cwd) { sources.insert(path) }
        }
        for item in items {
            let raw = item.raw
            switch raw["type"]?.stringValue {
            case "agentMessage":
                guard let next = answers.first(where: { $0.0.id == item.id }) else { continue }
                for reference in next.1 {
                    switch reference {
                    case let .citation(citation, purpose, page):
                        guard purpose == nil || purpose == "output" || purpose == "" else { continue }
                        switch citation.target {
                        case .file where page == nil:
                            file(citation.path, title: nil, item: item, isImage: false)
                        case let .web(address):
                            guard let url = webAddress(address.absoluteString) else { continue }
                            outputs.append(.init(id: "url:" + canonical(url), title: citation.label ?? pageName(url),
                                                 kind: .link(url), source: .task(threadID: threadID, turnID: turn.id, itemID: item.id),
                                                 producedAt: item.completedAt ?? turnTime))
                        default:
                            continue
                        }
                    case let .link(label, destination):
                        guard let path = filePath(destination),
                              !sources.contains(resolve(path, cwd: computer?.cwd) ?? "") else { continue }
                        file(path, title: label, item: item, isImage: false)
                    }
                }
            case "imageGeneration":
                guard raw["status"]?.stringValue == "completed", raw["failure"] == nil || raw["failure"] == .null,
                      let path = imagePath(raw) else { continue }
                file(path, title: nil, item: item, isImage: true)
            case "mcpToolCall":
                outputs += resources(of: item, turn: turn, threadID: threadID, at: item.completedAt ?? turnTime)
            default:
                continue
            }
        }
        return outputs
    }

    private static func imagePath(_ raw: JSONValue) -> String? {
        if let saved = raw["savedPath"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty {
            return isAbsolute(saved) ? saved : nil
        }
        if let file = raw["fileId"]?.stringValue, !file.isEmpty { return nil }
        guard let result = raw["result"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              isAbsolute(result), result.count <= 4096, !result.contains("\n"),
              names(of: result).last?.contains(".") == true else { return nil }
        return result
    }

    private static func resources(of item: CodexItemState, turn: CodexTurnState, threadID: String,
                                  at time: Date?) -> [PersonalAgentOutput] {
        let raw = item.raw
        guard raw["status"]?.stringValue == "completed", raw["error"] == nil || raw["error"] == .null,
              let result = raw["result"], result != .null,
              let meta = result["_meta"]?["openai/resourceActivities"],
              meta["version"] == .integer(1), case let .array(list)? = meta["resources"] else { return [] }
        struct Resource { let id: String; let url: URL; let title: String?; let produced: Bool }
        var resources: [Resource] = []
        for value in list {
            guard let id = value["id"]?.stringValue, !id.isEmpty, let url = webAddress(value["url"]?.stringValue),
                  case let .array(activities)? = value["activities"], !activities.isEmpty else { return [] }
            let names = activities.compactMap(\.stringValue)
            guard names.count == activities.count, names.allSatisfy(["read", "created", "updated"].contains) else { return [] }
            if let title = value["title"], title != .null, title.stringValue == nil { return [] }
            resources.append(.init(id: id, url: url, title: value["title"]?.stringValue, produced: names.contains { $0 != "read" }))
        }
        let scope = raw["pluginId"]?.stringValue ?? "mcp-server:" + (raw["server"]?.stringValue ?? "")
        return resources.filter(\.produced).map { resource in
            let title = resource.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .init(id: "provider:" + scope + ":" + resource.id,
                         title: title.flatMap { $0.isEmpty ? nil : $0 } ?? pageName(resource.url),
                         kind: .link(resource.url), source: .task(threadID: threadID, turnID: turn.id, itemID: item.id),
                         producedAt: time)
        }
    }

    static func outputs(of message: PersonalAgentMessage, roomID: String) -> [PersonalAgentOutput] {
        guard message.author == .agent, !message.isDeleted else { return [] }
        var outputs = message.attachments.compactMap { attachment -> PersonalAgentOutput? in
            if let url = attachment.url {
                return .init(id: "url:" + canonical(url), title: attachment.name, kind: .link(url),
                             source: .message(id: message.id), producedAt: message.createdAt)
            }
            guard attachment.type == "file", let file = attachment.fileID, !file.isEmpty, !attachment.isLoading else { return nil }
            return .init(id: "message-file:" + roomID + ":" + file, title: attachment.name, kind: .messageFile(attachment),
                         source: .message(id: message.id), producedAt: message.createdAt)
        }
        for case let .link(label, destination) in PersonalAgentPresentedReferences.references(message.text) {
            guard let url = webAddress(destination), !outputs.contains(where: { $0.id == "url:" + canonical(url) }) else { continue }
            outputs.append(.init(id: "url:" + canonical(url), title: label ?? pageName(url), kind: .link(url),
                                 source: .message(id: message.id), producedAt: message.createdAt))
        }
        return outputs
    }

    static func spawnedThreads(in items: [CodexItemState]) -> [String] {
        var threads: [String] = []
        for item in items {
            let raw = item.raw
            switch raw["type"]?.stringValue {
            case "subAgentActivity" where raw["kind"]?.stringValue == "started":
                if let id = raw["agentThreadId"]?.stringValue, !id.isEmpty { threads.append(id) }
            case "collabAgentToolCall" where raw["tool"]?.stringValue == "spawnAgent":
                if case let .array(ids)? = raw["receiverThreadIds"] {
                    threads += ids.compactMap { $0.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
                }
            default:
                continue
            }
        }
        return threads
    }

    static func webAddress(_ raw: String?) -> URL? {
        guard let raw, let components = URLComponents(string: raw.trimmingCharacters(in: .whitespaces)),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""), components.host?.isEmpty == false,
              components.user == nil, components.password == nil else { return nil }
        return components.url
    }

    static func namesItsOwnComputer(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        return host == "localhost" || host.hasSuffix(".localhost") || host == "::1" || host == "::"
            || host == "0.0.0.0" || host.hasPrefix("127.") || host.hasPrefix("::ffff:127.")
    }

    private static func filePath(_ destination: String) -> String? {
        var value = destination
        if value.hasPrefix("sandbox:") { value.removeFirst("sandbox:".count) }
        else if value.lowercased().hasPrefix("file://") {
            guard let url = URL(string: value), url.host == nil || url.host == "" else { return nil }
            return url.path
        }
        let hasScheme = value.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil
        if hasScheme, drive(of: value) == nil { return nil }
        if value.hasPrefix("#") { return nil }
        let path = value.split(separator: "#", maxSplits: 1).first.map(String.init) ?? value
        return path.removingPercentEncoding ?? path
    }

    static func resolve(_ raw: String, cwd: String?) -> String? {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        if drive(of: path) != nil, let cwd, drive(of: cwd) == nil { return nil }
        if isAbsolute(path) { return normalized(path) }
        guard let cwd, drive(of: cwd) == nil || PathRules.windows.isRelative(path) else { return nil }
        return normalized(cwd + "/" + path)
    }

    static func isAbsolute(_ path: String) -> Bool { path.hasPrefix("/") || drive(of: path) != nil }

    static func drive(of path: String) -> String? {
        let start = path.hasPrefix("/") ? path.dropFirst() : path[...]
        guard start.first?.isLetter == true, PathRules.windows.isAbsolute(String(start)) else { return nil }
        return start.prefix(2).uppercased()
    }

    static func names(of path: String) -> [String] {
        let isWindows = drive(of: path) != nil
        return path.split { $0 == "/" || isWindows && $0 == "\\" }.map(String.init)
    }

    static func normalized(_ path: String) -> String? {
        let drive = drive(of: path)
        var parts: [String] = []
        for part in names(of: path).dropFirst(drive == nil ? 0 : 1) {
            if part == "." { continue }
            if part == ".." { guard !parts.isEmpty else { return nil }; parts.removeLast(); continue }
            parts.append(part)
        }
        guard !parts.isEmpty else { return nil }
        if let drive { return ([drive] + parts).joined(separator: "\\") }
        return "/" + parts.joined(separator: "/")
    }

    private static func canonical(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        components.fragment = nil
        if components.path.count > 1, components.path.hasSuffix("/") { components.path.removeLast() }
        return components.url?.absoluteString ?? url.absoluteString
    }

    private static func pageName(_ url: URL) -> String {
        let host = (url.host ?? "").replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression)
        return url.path == "/" || url.path.isEmpty ? host : host + url.path
    }
}

@MainActor @Observable
final class PersonalAgentOutputs {
    enum ScopePhase: Equatable {
        case idle, loading, loaded
        case failed(PersonalAgentFailure)
    }

    private(set) var items: [PersonalAgentOutput] = []
    private(set) var scope: ScopePhase = .idle
    private(set) var isReading = false
    private(set) var checkedTasks = 0
    private(set) var hasEarlier = false
    private(set) var checkedAllMessages = false
    private(set) var failure: PersonalAgentFailure?

    private struct Unit: Equatable { let threadID: String; let cursor: String? }
    private enum Pass { case first, earlier, retry }
    private struct Child: Hashable { let threadID: String; let parentID: String }
    private struct Stamp { let deleted: Bool; let time: Date? }

    let roomID: String
    @ObservationIgnored private var roomEntries: [String: [PersonalAgentOutput]] = [:]
    @ObservationIgnored private var stamps: [String: Stamp] = [:]
    @ObservationIgnored private var taskEntries: [String: [PersonalAgentOutput]] = [:]
    @ObservationIgnored private var queue: [Unit] = []
    @ObservationIgnored private var failedUnits: [Unit] = []
    @ObservationIgnored private var failedChildren: [Child] = []
    @ObservationIgnored private var environments: [String: PersonalAgentOutputEnvironment] = [:]
    @ObservationIgnored private var parents: [String: String] = [:]
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var notChildren: Set<Child> = []
    @ObservationIgnored private var cursors: [String: Set<String>] = [:]
    @ObservationIgnored private var checked: Set<String> = []
    @ObservationIgnored private var roomCursor: String?
    @ObservationIgnored private var roomCursorTaken = false
    @ObservationIgnored private var roomCursors: Set<String> = []
    @ObservationIgnored private var roomFailed = false
    @ObservationIgnored var task: Task<Void, Never>?

    static let firstPages = 8
    static let unitsPerRead = 4
    nonisolated static let itemPagesPerTurn = 20

    init(roomID: String) { self.roomID = roomID }

    func noteRoom(_ messages: [PersonalAgentMessage]) {
        var changed = false
        for message in messages {
            let time = message.updatedAt ?? message.createdAt
            if let stamp = stamps[message.id] {
                if stamp.deleted { continue }
                if !message.isDeleted, let old = stamp.time, let new = time, new < old { continue }
            }
            stamps[message.id] = .init(deleted: message.isDeleted, time: time)
            let outputs = PersonalAgentOutputScan.outputs(of: message, roomID: roomID)
            if (roomEntries[message.id] ?? []) != outputs {
                roomEntries[message.id] = outputs.isEmpty ? nil : outputs
                changed = true
            }
        }
        if changed { publish() }
    }

    func noteConversation(before: String?, loaded: Bool) {
        guard loaded, !roomCursorTaken else { return }
        if before == nil, !checkedAllMessages { checkedAllMessages = true; updateEarlier() }
    }

    func start(reader: any PersonalAgentClient, agent: PersonalAgent, conversationBefore: String?,
               isCurrent: @escaping @MainActor () -> Bool, failed: @escaping @MainActor (Error) -> Void) {
        guard scope == .idle, task == nil else { return }
        run(reader: reader, agent: agent, conversationBefore: conversationBefore, pass: .first, isCurrent: isCurrent, failed: failed)
    }

    func readEarlier(reader: any PersonalAgentClient, agent: PersonalAgent, conversationBefore: String?,
                     isCurrent: @escaping @MainActor () -> Bool, failed: @escaping @MainActor (Error) -> Void) {
        guard task == nil else { return }
        run(reader: reader, agent: agent, conversationBefore: conversationBefore, pass: .earlier, isCurrent: isCurrent, failed: failed)
    }

    func retry(reader: any PersonalAgentClient, agent: PersonalAgent, conversationBefore: String?,
               isCurrent: @escaping @MainActor () -> Bool, failed: @escaping @MainActor (Error) -> Void) {
        guard task == nil else { return }
        if case .failed = scope { scope = .idle }
        let units = failedUnits
        queue = units + queue
        failedUnits = []
        failure = nil
        let children = failedChildren
        failedChildren = []
        run(reader: reader, agent: agent, conversationBefore: conversationBefore, pass: .retry, retrying: units, children: children,
            isCurrent: isCurrent, failed: failed)
    }

    func cancel() {
        task?.cancel()
        task = nil
        isReading = false
    }

    private func run(reader: any PersonalAgentClient, agent: PersonalAgent, conversationBefore: String?, pass: Pass,
                     retrying: [Unit] = [], children: [Child] = [], isCurrent: @escaping @MainActor () -> Bool,
                     failed: @escaping @MainActor (Error) -> Void) {
        isReading = true
        task = Task { [weak self] in
            await self?.read(reader: reader, agent: agent, conversationBefore: conversationBefore, pass: pass,
                             retrying: retrying, children: children, isCurrent: isCurrent, failed: failed)
            guard let self, isCurrent() else { return }
            self.task = nil
            self.isReading = false
            self.updateEarlier()
        }
    }

    private func read(reader: any PersonalAgentClient, agent: PersonalAgent, conversationBefore: String?, pass: Pass,
                      retrying: [Unit], children: [Child], isCurrent: @escaping @MainActor () -> Bool,
                      failed: @escaping @MainActor (Error) -> Void) async {
        func fail(_ error: Error) -> PersonalAgentFailure {
            let value = error as? PersonalAgentFailure ?? .network
            failed(error)
            return value
        }
        if pass == .earlier || (pass == .retry && roomFailed) { await readEarlierMessages(reader: reader, agent: agent, conversationBefore: conversationBefore,
                                            isCurrent: isCurrent, fail: fail) }
        guard isCurrent() else { return }
        if scope != .loaded {
            scope = .loading
            do {
                let threads = try await reader.outputThreads(for: agent)
                guard isCurrent() else { return }
                for thread in threads where known.insert(thread).inserted { queue.append(.init(threadID: thread, cursor: nil)) }
                scope = .loaded
            } catch {
                guard isCurrent() else { return }
                scope = .failed(fail(error))
                return
            }
        }
        for child in children {
            await admit(child, reader: reader, agent: agent, isCurrent: isCurrent, fail: fail)
            guard isCurrent() else { return }
        }
        var budget = pass == .earlier ? Self.unitsPerRead : Self.firstPages + retrying.count
        while budget > 0, let index = queue.firstIndex(where: { pass == .earlier || $0.cursor == nil || retrying.contains($0) }) {
            let unit = queue.remove(at: index)
            budget -= 1
            do {
                try await read(unit, reader: reader, agent: agent, isCurrent: isCurrent, fail: fail)
            } catch is CancellationError {
                return
            } catch {
                guard isCurrent() else { return }
                failedUnits.append(unit)
                failure = fail(error)
                if failure == .accountChanged || failure == .signInRequired { return }
            }
            guard isCurrent() else { return }
        }
    }

    private func read(_ unit: Unit, reader: any PersonalAgentClient, agent: PersonalAgent,
                      isCurrent: @escaping @MainActor () -> Bool, fail: (Error) -> PersonalAgentFailure) async throws {
        let thread = unit.threadID
        try await learnEnvironment(of: thread, reader: reader, agent: agent, isCurrent: isCurrent)
        let page = try await Self.read(unit.threadID, cursor: unit.cursor, seen: cursors[thread] ?? [],
                                       environment: resolvedEnvironment(of: thread), reader: reader, agent: agent)
        guard isCurrent() else { throw CancellationError() }
        if let cursor = unit.cursor { cursors[thread, default: []].insert(cursor) }
        for (turn, outputs) in page.outputs { taskEntries[thread + "\u{0}" + turn] = outputs.isEmpty ? nil : outputs }
        if checked.insert(thread).inserted { checkedTasks = checked.count }
        if let next = page.nextCursor { queue.append(.init(threadID: thread, cursor: next)) }
        publish()
        for child in page.spawned where !known.contains(child) {
            await admit(.init(threadID: child, parentID: thread), reader: reader, agent: agent, isCurrent: isCurrent, fail: fail)
            guard isCurrent() else { throw CancellationError() }
        }
    }

    private func learnEnvironment(of thread: String, reader: any PersonalAgentClient, agent: PersonalAgent,
                                  isCurrent: @escaping @MainActor () -> Bool, visited: Set<String> = []) async throws {
        if environments[thread] == nil {
            let metadata = try await reader.outputThread(thread, for: agent)
            guard isCurrent() else { throw CancellationError() }
            let named = PersonalAgentOutputEnvironment(thread: metadata.raw)
            if named == .parents, let parent = PersonalAgentOutputEnvironment.parent(of: metadata.raw), parent != thread,
               known.contains(parent), parents[thread] == nil {
                let verified = try await reader.outputChild(thread, of: parent, for: agent)
                guard isCurrent() else { throw CancellationError() }
                if verified != nil { parents[thread] = parent }
            }
            environments[thread] = named
        }
        if environments[thread] == .parents, let parent = parents[thread], !visited.contains(parent) {
            try await learnEnvironment(of: parent, reader: reader, agent: agent, isCurrent: isCurrent,
                                       visited: visited.union([thread]))
        }
    }

    private struct PageRead: Sendable {
        let outputs: [(turn: String, outputs: [PersonalAgentOutput])]
        let spawned: [String]
        let nextCursor: String?
    }

    private nonisolated static func read(_ thread: String, cursor: String?, seen: Set<String>,
                                         environment: PersonalAgentOutputEnvironment,
                                         reader: any PersonalAgentClient, agent: PersonalAgent) async throws -> PageRead {
        let page = try await reader.outputTurns(thread, cursor: cursor, for: agent)
        if let next = page.nextCursor {
            guard next != cursor, !seen.contains(next), !page.turns.isEmpty else { throw PersonalAgentFailure.invalidResponse }
        }
        var outputs: [(turn: String, outputs: [PersonalAgentOutput])] = []
        var spawned: [String] = []
        for turn in page.turns.reversed() {
            var items: [CodexItemState] = []
            var itemCursor: String?
            var itemCursors = Set<String>()
            var pages = 0
            repeat {
                try Task.checkCancellation()
                guard pages < itemPagesPerTurn else { throw PersonalAgentFailure.tooLarge }
                let itemPage = try await reader.outputItems(thread, turnID: turn.id, cursor: itemCursor, for: agent)
                guard itemPage.entries.allSatisfy({ $0.turnID == turn.id }) else { throw PersonalAgentFailure.invalidResponse }
                items += itemPage.entries.map(\.item)
                if let next = itemPage.nextCursor {
                    if let itemCursor { itemCursors.insert(itemCursor) }
                    guard next != itemCursor, !itemCursors.contains(next), !itemPage.entries.isEmpty else {
                        throw PersonalAgentFailure.invalidResponse
                    }
                }
                itemCursor = itemPage.nextCursor
                pages += 1
            } while itemCursor != nil
            outputs.append((turn.id, PersonalAgentOutputScan.outputs(of: turn, items: items, threadID: thread,
                                                                    environment: environment)))
            spawned += PersonalAgentOutputScan.spawnedThreads(in: items)
        }
        return .init(outputs: outputs, spawned: spawned, nextCursor: page.nextCursor)
    }

    private func admit(_ child: Child, reader: any PersonalAgentClient, agent: PersonalAgent,
                       isCurrent: @escaping @MainActor () -> Bool, fail: (Error) -> PersonalAgentFailure) async {
        guard !known.contains(child.threadID), !notChildren.contains(child) else { return }
        do {
            let read = try await reader.outputChild(child.threadID, of: child.parentID, for: agent)
            guard isCurrent() else { return }
            guard let metadata = read else { notChildren.insert(child); return }
            guard known.insert(child.threadID).inserted else { return }
            environments[child.threadID] = PersonalAgentOutputEnvironment(thread: metadata.raw)
            parents[child.threadID] = child.parentID
            queue.append(.init(threadID: child.threadID, cursor: nil))
        } catch {
            guard isCurrent() else { return }
            failedChildren.append(child)
            failure = fail(error)
        }
    }

    private func resolvedEnvironment(of thread: String) -> PersonalAgentOutputEnvironment {
        var current = thread
        var visited: Set<String> = []
        while visited.insert(current).inserted {
            switch environments[current] {
            case .parents?:
                guard let parent = parents[current] else { return .unavailable }
                current = parent
            case let value?: return value
            case nil: return .unavailable
            }
        }
        return .unavailable
    }

    private func readEarlierMessages(reader: any PersonalAgentClient, agent: PersonalAgent, conversationBefore: String?,
                                     isCurrent: @escaping @MainActor () -> Bool, fail: (Error) -> PersonalAgentFailure) async {
        if !roomCursorTaken {
            guard !checkedAllMessages, let start = conversationBefore else { return }
            roomCursor = start
            roomCursorTaken = true
        }
        guard let cursor = roomCursor, roomCursors.insert(cursor).inserted else {
            roomCursor = nil
            return
        }
        do {
            let page = try await reader.messages(for: agent, before: cursor)
            guard isCurrent() else { return }
            roomFailed = false
            noteRoom(page.messages)
            roomCursor = page.before
            if page.before == nil || page.messages.isEmpty { roomCursor = nil; checkedAllMessages = true }
        } catch {
            guard isCurrent() else { return }
            roomCursors.remove(cursor)
            roomFailed = true
            failure = fail(error)
        }
    }

    private func updateEarlier() {
        let more = !queue.isEmpty || !checkedAllMessages
        if hasEarlier != more { hasEarlier = more }
    }

    private func publish() {
        var merged: [PersonalAgentOutput] = []
        var index: [String: Int] = [:]
        for output in Array(roomEntries.values.joined()) + Array(taskEntries.values.joined()) {
            if let at = index[output.id] {
                let existing = merged[at]
                if case .remoteFile(_, false) = existing.kind, case .remoteFile(_, true) = output.kind { merged[at] = output }
                else if let new = output.producedAt, existing.producedAt.map({ new > $0 }) ?? true { merged[at] = output }
                continue
            }
            index[output.id] = merged.count
            merged.append(output)
        }
        merged.sort { a, b in
            switch (a.producedAt, b.producedAt) {
            case let (x?, y?) where x != y: x > y
            case (_?, nil): true
            case (nil, _?): false
            default: a.id < b.id
            }
        }
        if merged != items { items = merged }
    }
}
