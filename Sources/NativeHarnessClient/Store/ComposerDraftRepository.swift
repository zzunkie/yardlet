import Foundation
import YardletAgentTools

struct TaskDraftSnapshot: Codable, Equatable {
    var text = ""
    var attachments: [CodexUserInput] = []
    var editState: ConversationEditState? = nil
    var isBashMode: Bool? = nil
    var diffComments: [DiffComment]? = nil
    var browserComments: [BrowserComment]? = nil
    var isEmpty: Bool {
        text.isEmpty && attachments.isEmpty && editState == nil && (diffComments ?? []).isEmpty
            && (browserComments ?? []).isEmpty
    }
}

struct HomeDraftSnapshot: Codable, Equatable {
    var text = ""
    var workspaceURL: URL?
    var projectID: UUID?
    var startsChat: Bool?
    var harness: HarnessKind?
    var hasPreparedWorkspace = false
    var connectionSelection: [HarnessKind: String]?
    var attachments: [CodexUserInput]?
    var worktreeProjectIDs: Set<UUID>?
    var modelChoices: [HarnessKind: NewTaskModelChoice]?
    var suggestion: NewTaskSuggestionOrigin?
}

struct NewTaskModelChoice: Codable, Equatable, Sendable {
    var model: String?
    var effort: String?
    var serviceTier: String?
    var permissionMode: String?

    init(model: String?, effort: String? = nil, serviceTier: String? = nil, permissionMode: String? = nil) {
        self.model = model
        self.effort = effort
        self.serviceTier = serviceTier
        self.permissionMode = permissionMode
    }

    init(_ selection: CodexModelSelection) {
        self.init(model: selection.model, effort: selection.reasoningEffort, serviceTier: selection.serviceTier)
    }

    var codexSelection: CodexModelSelection? {
        model.map { CodexModelSelection(model: $0, reasoningEffort: effort, serviceTier: serviceTier) }
    }

    var codexRunLocation: CodexRunLocation {
        CodexRunLocation.stored(permissionMode)
    }

    func permissionName(for harness: HarnessKind) -> String? {
        if harness == .codex { return codexRunLocation.displayName }
        guard let permissionMode else { return nil }
        switch harness {
        case .claudeCode: return ClaudePermissionMode.displayName(permissionMode) ?? permissionMode
        case .antigravityCLI: return AntigravityPermissionMode.displayName(permissionMode) ?? permissionMode
        default: return permissionMode
        }
    }

    func providerOptions(for harness: HarnessKind) -> [String: String] {
        switch harness {
        case .claudeCode:
            var options: [String: String] = [:]
            if let model { options[ClaudeLaunchOption.model] = model }
            if let effort { options[ClaudeLaunchOption.effort] = effort }
            if let permissionMode { options[ClaudeLaunchOption.permissionMode] = permissionMode }
            return options
        case .codex:
            var options: [String: String] = [:]
            if let selection = codexSelection?.storedValue { options[CodexModelSelection.storageKey] = selection }
            if let location = codexRunLocation.storedValue { options[CodexRunLocation.storageKey] = location }
            return options
        case .antigravityCLI:
            var options: [String: String] = [:]
            if let model { options[StructuredHeadlessOptionID.model] = model }
            if let effort { options[StructuredHeadlessOptionID.reasoningEffort] = effort }
            if let permissionMode { options[StructuredHeadlessOptionID.permissionMode] = permissionMode }
            return options
        default:
            return [:]
        }
    }
}

extension NewTaskModelChoice {
    static func permission(fromTool value: String, harness: HarnessKind) -> NewTaskModelChoice? {
        switch harness {
        case .claudeCode:
            OtherAppScheduleImport.claudePermissionMode(value).map { NewTaskModelChoice(model: nil, permissionMode: $0) }
        case .codex:
            (value == "default" || value == "workspaceWrite" ? .askForApproval : CodexRunLocation(rawValue: value))
                .map { NewTaskModelChoice(model: nil, permissionMode: $0.storedValue) }
        case .antigravityCLI:
            switch value {
            case AntigravityPermissionMode.standard:
                NewTaskModelChoice(model: nil, permissionMode: nil)
            case AntigravityPermissionMode.plan, AntigravityPermissionMode.acceptEdits,
                 AntigravityPermissionMode.auto, AntigravityPermissionMode.bypass:
                NewTaskModelChoice(model: nil, permissionMode: value)
            default:
                nil
            }
        default:
            nil
        }
    }

    func toolPermission(for harness: HarnessKind) -> String? {
        switch harness {
        case .claudeCode: permissionMode == ClaudePermissionMode.manual ? "default" : permissionMode
        case .codex: codexRunLocation.rawValue
        default: permissionMode
        }
    }
}

struct ComposerDraftSnapshot: Codable, Equatable {
    var version = 1
    var home = HomeDraftSnapshot()
    var tasks: [UUID: TaskDraftSnapshot] = [:]
    var heldSwitches: [UUID: HarnessKind]?
}

@MainActor
protocol ComposerDraftRepository {
    func load() throws -> ComposerDraftSnapshot
    func save(_ snapshot: ComposerDraftSnapshot, saved: @escaping StateFileWriter.Done)
}

@MainActor
final class InMemoryComposerDraftRepository: ComposerDraftRepository {
    var snapshot = ComposerDraftSnapshot()
    func load() -> ComposerDraftSnapshot { snapshot }
    func save(_ snapshot: ComposerDraftSnapshot, saved: @escaping StateFileWriter.Done) {
        self.snapshot = snapshot
        saved(true)
    }
}

struct FileComposerDraftRepository: ComposerDraftRepository {
    let directoryURL: URL
    var fileURL: URL { directoryURL.appending(path: "drafts.json") }

    func load() throws -> ComposerDraftSnapshot {
        StateFileWriter.shared.flush()
        struct Header: Decodable { let version: Int }
        struct Saved: Decodable {
            let home: SavedEntry<HomeDraftSnapshot>
            let tasks: SavedEntriesByID<TaskDraftSnapshot>
        }
        struct Held: Decodable { let heldSwitches: [UUID: HarnessKind]? }
        return try StateFile.readOrSetAside(fileURL) { data in
            guard try JSONDecoder().decode(Header.self, from: data).version == 1 else {
                throw CocoaError(.coderReadCorrupt)
            }
            let saved = try JSONDecoder().decode(Saved.self, from: data)
            if saved.home.entry == nil || !saved.tasks.isWhole { StateFile.setPartAside(fileURL) }
            return ComposerDraftSnapshot(home: saved.home.entry ?? HomeDraftSnapshot(), tasks: saved.tasks.entries,
                                         heldSwitches: (try? JSONDecoder().decode(Held.self, from: data))?.heldSwitches)
        } ?? ComposerDraftSnapshot()
    }

    func save(_ snapshot: ComposerDraftSnapshot, saved: @escaping StateFileWriter.Done) {
        let directoryURL = directoryURL, fileURL = fileURL
        StateFileWriter.shared.write(fileURL, done: saved) {
            let manager = FileManager.default
            try manager.createDirectory(at: directoryURL, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
            try StateFile.write(JSONEncoder().encode(snapshot), to: fileURL, isPrivate: true)
        }
    }
}
