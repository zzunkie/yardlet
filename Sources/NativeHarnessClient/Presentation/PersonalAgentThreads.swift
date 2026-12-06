import Foundation

struct PersonalAgentThread: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case conversation, task }

    let id: String
    let kind: Kind
    let isCurrentRoot: Bool
    let parentID: String?
    let attachedAt: Date?
    var title: String?
    var preview: String?
    var status: CodexThreadRuntimeStatus?
    var createdAt: Date?
    var updatedAt: Date?
    var environmentID: String?
    var folder: String?
    var failure: PersonalAgentFailure?

    var displayTitle: String {
        title ?? preview ?? (kind == .task ? L10n.string("Codex task") : L10n.string("Conversation"))
    }

    var activity: PersonalAgentActivity {
        let running = if case .active = status { true } else { false }
        return PersonalAgentActivity(id: id, title: displayTitle, status: running ? .running : .unknown,
                                     outcome: status == .systemError ? .failed : .unknown,
                                     updatedAt: updatedAt ?? createdAt, preview: preview)
    }

    init(binding: PersonalAgentThreadBinding, currentRoot: String?, thread: CodexThreadState?,
         failure: PersonalAgentFailure? = nil) {
        id = binding.id
        isCurrentRoot = binding.id == currentRoot
        parentID = binding.parentID
        attachedAt = binding.attachedAt
        self.failure = failure
        let source = thread?.raw["threadSource"]?.stringValue
        kind = switch source {
        case "aeon": .conversation
        case "aeon_child": .task
        default: binding.parentID == nil || binding.id == currentRoot ? .conversation : .task
        }
        guard let thread else { return }
        title = Self.line(thread.name)
        preview = Self.line(thread.preview)
        status = thread.status
        createdAt = thread.createdAt
        updatedAt = thread.updatedAt
        if case let .computer(id, cwd) = PersonalAgentOutputEnvironment(thread: thread.raw) {
            environmentID = id
            folder = Self.folder(cwd ?? thread.workspacePath)
        }
    }

    private static func line(_ value: String?) -> String? {
        let words = (value ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return nil }
        return words.count > 120 ? String(words.prefix(119)) + "…" : words
    }

    static func folder(_ path: String?) -> String? {
        guard let path, path.hasPrefix("/") || path.hasPrefix("\\") || path.dropFirst().hasPrefix(":") else { return nil }
        let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        return last?.isEmpty == false && last?.hasSuffix(":") == false ? last : nil
    }
}

enum PersonalAgentThreadPlace: Equatable, Sendable {
    case cloud
    case computer(name: String, folder: String?)
    case unlistedComputer

    init?(_ thread: PersonalAgentThread, computers: [PersonalAgentComputer]?) {
        guard let environment = thread.environmentID else { return nil }
        guard let computer = computers?.first(where: { $0.id == environment }) else {
            self = .unlistedComputer
            return
        }
        self = computer.isCloud ? .cloud : .computer(name: computer.name, folder: thread.folder)
    }

    var text: String {
        switch self {
        case .cloud: L10n.string("Cloud computer")
        case let .computer(name, folder?): name + " · " + folder
        case let .computer(name, nil): name
        case .unlistedComputer: L10n.string("Another computer")
        }
    }
}

enum PersonalAgentThreads {
    static let limit = 50
    static let concurrentReads = 6

    static func read(from reader: any PersonalAgentClient, agent: PersonalAgent) async throws -> [PersonalAgentThread] {
        let bindings = Array(try await reader.boundThreads(for: agent).prefix(limit))
        var threads: [Int: PersonalAgentThread] = [:]
        var start = 0
        while start < bindings.count {
            let batch = Array(bindings[start..<min(start + concurrentReads, bindings.count)].enumerated())
                .map { ($0.offset + start, $0.element) }
            try await withThrowingTaskGroup(of: (Int, PersonalAgentThread).self) { group in
                for (index, binding) in batch {
                    group.addTask {
                        do {
                            let thread = try await reader.outputThread(binding.id, for: agent)
                            return (index, PersonalAgentThread(binding: binding, currentRoot: agent.rootThreadID, thread: thread))
                        } catch let failure as PersonalAgentFailure where failure != .accountChanged && failure != .signInRequired {
                            return (index, PersonalAgentThread(binding: binding, currentRoot: agent.rootThreadID, thread: nil,
                                                               failure: failure))
                        }
                    }
                }
                for try await (index, thread) in group { threads[index] = thread }
            }
            try Task.checkCancellation()
            start += concurrentReads
        }
        return sorted(bindings.indices.compactMap { threads[$0] })
    }

    static func sorted(_ threads: [PersonalAgentThread]) -> [PersonalAgentThread] {
        threads.enumerated().sorted { a, b in
            let (da, db) = (a.element.updatedAt ?? a.element.createdAt ?? a.element.attachedAt,
                            b.element.updatedAt ?? b.element.createdAt ?? b.element.attachedAt)
            switch (da, db) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }
}
