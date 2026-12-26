import Foundation

enum SessionListFollow {
    static let interval: TimeInterval = 10 * 60

    struct Entry: Equatable, Sendable {
        var conversation: ImportableConversation
        var isArchived: Bool
        var sourceTitle: String?

        var lastActivity: Date { conversation.updatedAt }
    }

    struct Plan: Equatable, Sendable {
        var imports: [ImportableConversation] = []
        var activity: [UUID: Date] = [:]
        var titles: [UUID: String] = [:]
        var archives: [UUID: Date] = [:]
        var folders: [UUID: URL] = [:]
        var keptListedReleased: Set<UUID> = []

        var isEmpty: Bool {
            imports.isEmpty && activity.isEmpty && titles.isEmpty && archives.isEmpty && folders.isEmpty
                && keptListedReleased.isEmpty
        }
    }

    struct IndexedSession: Hashable, Sendable {
        let harness: HarnessKind
        let providerSessionID: String

        init(harness: HarnessKind, providerSessionID: String) {
            self.harness = harness
            self.providerSessionID = providerSessionID.lowercased()
        }
    }

    struct State {
        var tasks: [SessionRecord]
        var indexed: Set<IndexedSession>
        var task: (ImportableConversation) -> SessionRecord?
        var isBusy: (SessionRecord) -> Bool
        var keptListed: Set<UUID> = []
        var skipsFolder: (URL) -> Bool = SessionListFollow.isTemporaryFolder
        var folderExists: (URL) -> Bool = { !DiskLook.isQuick($0) || TaskFolderMissing(workspaceURL: $0) == nil }
        var now = Date()
    }

    static func plan(_ entries: [Entry], state: State) -> Plan {
        var plan = Plan()
        var planned = Set<String>()
        var seenTasks = Set<UUID>()
        for entry in entries {
            let conversation = entry.conversation
            if let task = state.task(conversation) {
                guard seenTasks.insert(task.id).inserted else { continue }
                if let folder = movedFolder(of: task, in: conversation, folderExists: state.folderExists) {
                    plan.folders[task.id] = folder
                }
                if entry.isArchived {
                    if canArchive(task, archivedAt: entry, state: state) { plan.archives[task.id] = entry.lastActivity }
                    continue
                }
                if state.keptListed.contains(task.id) { plan.keptListedReleased.insert(task.id) }
                if entry.lastActivity > task.updatedAt { plan.activity[task.id] = entry.lastActivity }
                if task.titleOrigin == .provider,
                   let title = SessionTitleProjection.normalizedProviderTitle(entry.sourceTitle), title != task.title {
                    plan.titles[task.id] = title
                }
                continue
            }
            guard !entry.isArchived,
                  !state.indexed.contains(IndexedSession(harness: conversation.harness,
                                                         providerSessionID: conversation.providerSessionID)),
                  !state.skipsFolder(conversation.workspaceURL),
                  !mayBeStarting(conversation, tasks: state.tasks, now: state.now),
                  planned.insert(conversation.id).inserted else { continue }
            plan.imports.append(conversation)
        }
        return plan
    }

    static func movedFolder(of task: SessionRecord, in conversation: ImportableConversation,
                            folderExists: (URL) -> Bool = { TaskFolderMissing(workspaceURL: $0) == nil }) -> URL? {
        guard task.harness == .claudeCode, !Project.isSamePath(task.workspaceURL, conversation.workspaceURL),
              !folderExists(task.workspaceURL), folderExists(conversation.workspaceURL) else { return nil }
        return conversation.workspaceURL
    }

    static func canArchive(_ task: SessionRecord, archivedAt entry: Entry, state: State) -> Bool {
        !task.isPinned && !state.keptListed.contains(task.id) && !state.isBusy(task)
            && task.updatedAt <= entry.lastActivity
    }

    static func mayBeStarting(_ conversation: ImportableConversation, tasks: [SessionRecord], now: Date) -> Bool {
        let folder = ProjectSidebarPresentation.folderKey(for: conversation.workspaceURL)
        return tasks.contains { task in
            task.harness == conversation.harness && task.providerSessionID == nil
                && now.timeIntervalSince(task.createdAt) < interval
                && task.createdAt <= conversation.updatedAt.addingTimeInterval(60)
                && ProjectSidebarPresentation.folderKey(for: task.workspaceURL) == folder
        }
    }

    static func isTemporaryFolder(_ folder: URL) -> Bool {
        let named = folder.standardizedFileURL
        let path = (DiskLook.isQuick(named) ? named.resolvingSymlinksInPath() : named).path(percentEncoded: false)
        let temporary = URL(filePath: NSTemporaryDirectory(), directoryHint: .isDirectory)
            .standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let roots = [temporary, "/private/var/folders/", "/var/folders/", "/private/tmp/", "/tmp/"]
        return roots.contains { PathRules.current.isInside(path, folder: $0) }
    }

    struct Schedule: Equatable, Sendable {
        private(set) var lastStart: Date?
        private(set) var isRunning = false

        mutating func begin(at now: Date, asked: Bool = false) -> Bool {
            guard !isRunning else { return false }
            if !asked, let lastStart, (0..<SessionListFollow.interval).contains(now.timeIntervalSince(lastStart)) { return false }
            lastStart = now
            isRunning = true
            return true
        }

        mutating func end() { isRunning = false }
    }
}
