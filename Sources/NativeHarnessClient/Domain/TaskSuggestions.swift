import Foundation
import Observation
import YardletAgentTools

struct TaskSuggestionResolution: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case started
        case dismissed
        case sentHere
    }

    var outcome: Outcome
    var at: Date
    var startedTaskID: UUID? = nil
}

protocol TaskSuggestionRepository {
    func load(for taskID: UUID) -> [String: TaskSuggestionResolution]
    func save(_ resolutions: [String: TaskSuggestionResolution], for taskID: UUID)
    func remove(for taskID: UUID)
}

struct UserDefaultsTaskSuggestionRepository: TaskSuggestionRepository {
    let defaults: UserDefaults
    let keyPrefix: String

    init(defaults: UserDefaults = .yardlet, keyPrefix: String = "Yardlet.taskSuggestions.") {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    private struct Snapshot: Codable {
        var version = 1
        var resolutions: [String: TaskSuggestionResolution]
    }

    func load(for taskID: UUID) -> [String: TaskSuggestionResolution] {
        guard let data = defaults.data(forKey: keyPrefix + taskID.uuidString),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return [:] }
        return snapshot.resolutions
    }

    func save(_ resolutions: [String: TaskSuggestionResolution], for taskID: UUID) {
        guard !resolutions.isEmpty else { return remove(for: taskID) }
        guard let data = try? JSONEncoder().encode(Snapshot(resolutions: resolutions)) else { return }
        defaults.set(data, forKey: keyPrefix + taskID.uuidString)
    }

    func remove(for taskID: UUID) {
        defaults.removeObject(forKey: keyPrefix + taskID.uuidString)
    }
}

final class InMemoryTaskSuggestionRepository: TaskSuggestionRepository {
    private(set) var resolutionsByTask: [UUID: [String: TaskSuggestionResolution]] = [:]

    init(_ resolutionsByTask: [UUID: [String: TaskSuggestionResolution]] = [:]) {
        self.resolutionsByTask = resolutionsByTask
    }

    func load(for taskID: UUID) -> [String: TaskSuggestionResolution] { resolutionsByTask[taskID] ?? [:] }
    func save(_ resolutions: [String: TaskSuggestionResolution], for taskID: UUID) {
        resolutionsByTask[taskID] = resolutions.isEmpty ? nil : resolutions
    }
    func remove(for taskID: UUID) { resolutionsByTask[taskID] = nil }
}

@MainActor @Observable
final class TaskSuggestionStore {
    static let keptPerTask = 100

    private(set) var revision = 0
    @ObservationIgnored private var loaded: [UUID: [String: TaskSuggestionResolution]] = [:]
    @ObservationIgnored private let repository: any TaskSuggestionRepository
    @ObservationIgnored var now: () -> Date = Date.init

    init(repository: any TaskSuggestionRepository) {
        self.repository = repository
    }

    func resolution(of suggestionID: String, in taskID: UUID) -> TaskSuggestionResolution? {
        _ = revision
        return resolutions(for: taskID)[suggestionID]
    }

    @discardableResult
    func dismiss(_ suggestionID: String, in taskID: UUID) -> TaskSuggestionResolution? {
        let previous = resolutions(for: taskID)[suggestionID]
        guard previous == nil else { return previous }
        update(taskID) { $0[suggestionID] = TaskSuggestionResolution(outcome: .dismissed, at: now()) }
        return nil
    }

    func markStarted(_ suggestionID: String, in taskID: UUID, startedTaskID: UUID) {
        progressByKey[ProgressKey(taskID: taskID, suggestionID: suggestionID)] = nil
        update(taskID) {
            $0[suggestionID] = TaskSuggestionResolution(outcome: .started, at: now(), startedTaskID: startedTaskID)
        }
    }

    func markSentHere(_ suggestionID: String, in taskID: UUID) {
        progressByKey[ProgressKey(taskID: taskID, suggestionID: suggestionID)] = nil
        update(taskID) { $0[suggestionID] = TaskSuggestionResolution(outcome: .sentHere, at: now()) }
    }

    enum Progress: Equatable, Sendable {
        case starting
        case sending
        case failed(String)

        var isUnderWay: Bool { self == .starting || self == .sending }
    }

    private struct ProgressKey: Hashable {
        var taskID: UUID
        var suggestionID: String
    }

    private var progressByKey: [ProgressKey: Progress] = [:]
    private var choiceByKey: [ProgressKey: TaskSuggestionStartChoice] = [:]

    func choice(of suggestionID: String, in taskID: UUID) -> TaskSuggestionStartChoice? {
        choiceByKey[ProgressKey(taskID: taskID, suggestionID: suggestionID)]
    }

    func setChoice(_ value: TaskSuggestionStartChoice?, of suggestionID: String, in taskID: UUID) {
        let key = ProgressKey(taskID: taskID, suggestionID: suggestionID)
        guard choiceByKey[key] != value else { return }
        choiceByKey[key] = value
    }

    func progress(of suggestionID: String, in taskID: UUID) -> Progress? {
        progressByKey[ProgressKey(taskID: taskID, suggestionID: suggestionID)]
    }

    func setProgress(_ value: Progress?, of suggestionID: String, in taskID: UUID) {
        progressByKey[ProgressKey(taskID: taskID, suggestionID: suggestionID)] = value
    }

    func remove(for taskID: UUID) {
        loaded[taskID] = nil
        repository.remove(for: taskID)
        revision += 1
    }

    private func resolutions(for taskID: UUID) -> [String: TaskSuggestionResolution] {
        if let resolutions = loaded[taskID] { return resolutions }
        let resolutions = repository.load(for: taskID)
        loaded[taskID] = resolutions
        return resolutions
    }

    private func update(_ taskID: UUID, _ change: (inout [String: TaskSuggestionResolution]) -> Void) {
        var resolutions = resolutions(for: taskID)
        change(&resolutions)
        if resolutions.count > Self.keptPerTask {
            let oldest = resolutions.sorted { $0.value.at < $1.value.at }.prefix(resolutions.count - Self.keptPerTask)
            for (id, _) in oldest { resolutions[id] = nil }
        }
        loaded[taskID] = resolutions
        repository.save(resolutions, for: taskID)
        revision += 1
    }
}

struct NewTaskSuggestionOrigin: Codable, Equatable, Sendable {
    var sourceTaskID: UUID
    var suggestionID: String
    var title: String?
    var prompt: String
    var parentTaskID: UUID? = nil

    func title(for submittedPrompt: String) -> String? {
        guard let title, !title.isEmpty, !prompt.isEmpty, submittedPrompt.contains(prompt) else { return nil }
        return title
    }
}

struct SuggestedTaskPlace: Equatable {
    var folder: URL?
    var project: Project?
    var startsInNewWorktree: Bool

    static func of(
        _ suggestion: ConversationTaskSuggestion,
        from source: SessionRecord,
        in projects: [Project],
        worktreeByDefault: (UUID) -> Bool = { _ in false },
        isRepository: (URL) -> Bool = SuggestedTaskPlace.isInRepository,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> SuggestedTaskPlace {
        let projects = projects.filter { !$0.isHidden }
        if suggestion.startsAsChat {
            return SuggestedTaskPlace(folder: nil, project: nil, startsInNewWorktree: false)
        }
        if let cwd = suggestion.cwd {
            let folder = URL(filePath: cwd, directoryHint: .isDirectory).standardizedFileURL
            return SuggestedTaskPlace(folder: folder, project: ProjectProjection.project(containingRoot: folder, in: projects),
                                      startsInNewWorktree: isRepository(folder))
        }
        if ProjectProjection.isChat(source, in: projects),
           source.isMovedToChats || ChatWorkspaces.isChat(source.workspaceURL, home: home) {
            return SuggestedTaskPlace(folder: nil, project: nil, startsInNewWorktree: false)
        }
        let origin = source.originWorkspaceURL
        let project = origin.flatMap { ProjectProjection.project(containingRoot: $0, in: projects) }
            ?? ProjectProjection.project(for: source, in: projects)
        var folder = origin ?? source.workspaceURL
        if let project, !project.contains(root: folder) { folder = project.primaryRoot }
        let worktree = suggestion.startsInNewWorktree || origin != nil || project.map { worktreeByDefault($0.id) } == true
        return SuggestedTaskPlace(folder: folder, project: project, startsInNewWorktree: worktree && isRepository(folder))
    }

    static func isInRepository(_ folder: URL) -> Bool {
        GitWorktreeOriginResolver.isInRepository(folder)
    }
}

struct SuggestedTaskStart: Equatable {
    var parent: SessionRecord
    var place: SuggestedTaskPlace
}

struct TaskSuggestionStartChoice: Equatable {
    var harness: HarnessKind
    var providerOptions: [String: String]
    var place: SuggestedTaskPlace
    var connection: ProviderConnection? = nil
    var registersProject = false

    func moving(to folder: URL?, project: Project?, isRepository: (URL) -> Bool,
                registersProject: Bool = false) -> TaskSuggestionStartChoice {
        var choice = self
        choice.place = SuggestedTaskPlace(folder: folder, project: project,
                                          startsInNewWorktree: place.startsInNewWorktree && folder.map(isRepository) == true)
        choice.registersProject = folder != nil && registersProject
        return choice
    }

    func startingInNewWorktree(_ startsInNewWorktree: Bool, isRepository: (URL) -> Bool) -> TaskSuggestionStartChoice {
        var choice = self
        choice.place.startsInNewWorktree = startsInNewWorktree && place.folder.map(isRepository) == true
        return choice
    }
}

enum TaskSuggestionHereMessage {
    static func text(for suggestion: ConversationTaskSuggestion) -> String {
        func cleaned(_ value: String?) -> String {
            let line = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"[\p{Quotation_Mark}]"#, with: "'", options: .regularExpression)
            return line.count <= 200 ? line : String(line.prefix(199)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
        }
        let name = [cleaned(suggestion.title), cleaned(suggestion.tldr)].first { !$0.isEmpty }
            ?? suggestion.prompt.split(separator: "\n", maxSplits: 20, omittingEmptySubsequences: false)
                .prefix(20).map { cleaned(String($0)) }.first { !$0.isEmpty } ?? ""
        return "Do this task here: “\(name)”"
    }
}

enum TaskSuggestionToolCall {
    struct Suggestion: Equatable {
        var title: String?
        var prompt: String
        var tldr: String?
        var startsInNewWorktree: Bool
        var cwd: String? = nil
        var parentTaskReference: String? = nil
        var startsAsChat = false
    }

    static func suggestion(from arguments: JSONValue) -> Result<Suggestion, SuggestionError> {
        let prompt = (arguments["prompt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return .failure(.emptyPrompt) }
        guard prompt.count <= TaskSuggestionToolCatalog.maximumPromptLength else {
            return .failure(.promptTooLong(prompt.count))
        }
        func cleaned(_ key: String, limit: Int) -> String? {
            let text = String((arguments[key]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
            return text.isEmpty ? nil : text
        }
        let cwd = cleaned(TaskSuggestionToolCatalog.cwd, limit: 4_096).map(WorkspaceFileLocation.namedByAgent)
        let parent = cleaned(TaskSuggestionToolCatalog.parentTaskID, limit: 64)
        if cwd != nil, parent != nil { return .failure(.cwdAndParent) }
        let chat = arguments[TaskSuggestionToolCatalog.chat]?.boolValue == true
        if chat, cwd != nil || parent != nil { return .failure(.chatAndPlace) }
        if let cwd {
            guard PathRules.current.isAbsolute(cwd) else { return .failure(.cwdNotAbsolute(cwd)) }
            guard !PathRules.current.names(cwd).contains(where: { $0 == "." || $0 == ".." }) else {
                return .failure(.cwdDotSegment)
            }
        }
        if let parent, parent != TaskSuggestionToolCatalog.selfReference, UUID(uuidString: parent) == nil {
            return .failure(.parentNotATaskID(parent))
        }
        return .success(Suggestion(
            title: cleaned("title", limit: TaskSuggestionToolCatalog.maximumTitleLength),
            prompt: prompt,
            tldr: cleaned("tldr", limit: TaskSuggestionToolCatalog.maximumSummaryLength),
            startsInNewWorktree: !chat && arguments["useWorktree"]?.boolValue == true,
            cwd: cwd,
            parentTaskReference: parent,
            startsAsChat: chat
        ))
    }

    enum SuggestionError: Error, Equatable {
        case emptyPrompt
        case promptTooLong(Int)
        case cwdAndParent
        case chatAndPlace
        case cwdNotAbsolute(String)
        case cwdDotSegment
        case parentNotATaskID(String)

        var message: String {
            switch self {
            case .emptyPrompt: "prompt is required and cannot be empty."
            case let .promptTooLong(count):
                "prompt is too long (\(count) characters; the limit is \(TaskSuggestionToolCatalog.maximumPromptLength))."
            case .cwdAndParent:
                "Give cwd or parent_task_id, not both: a task nested under another starts in that task's project."
            case .chatAndPlace:
                "chat starts the task with no project, so it takes neither cwd nor parent_task_id."
            case let .cwdNotAbsolute(cwd):
                "cwd must be an absolute path\(PathRules.current.isWindows ? " with its drive, such as C:\\work\\shop" : "") "
                    + "(got \"\(cwd)\"). Omit cwd to use the current project."
            case .cwdDotSegment:
                "cwd must not contain \".\" or \"..\" segments. Pass the plain absolute path, or omit cwd to use the "
                    + "current project."
            case let .parentNotATaskID(value):
                "parent_task_id must be a task id from list_tasks or \"self\" (got \"\(value)\")."
            }
        }
    }

    @MainActor
    static func respond(
        to tool: String, arguments: JSONValue, taskID: UUID, store: TaskSuggestionStore, place: String? = nil,
        newTaskID: () -> String = TaskSuggestionToolCatalog.newTaskID
    ) -> AgentToolResult {
        switch tool {
        case TaskSuggestionToolCatalog.spawnTask:
            switch suggestion(from: arguments) {
            case let .failure(error):
                return .error(error.message)
            case .success:
                return .text(TaskSuggestionToolCatalog.notedResult(taskID: newTaskID(), place: place))
            }
        case TaskSuggestionToolCatalog.dismissTask:
            let id = (arguments["task_id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard TaskSuggestionToolCatalog.isTaskID(id) else {
                return .error("task_id must be the id returned by spawn_task (format: task_xxxxxxxx).")
            }
            switch store.dismiss(id, in: taskID)?.outcome {
            case nil:
                return .text("Task \(id) withdrawn \u{2014} the chip is no longer shown to the user. Continue your current work.")
            case .started:
                return .text("Task \(id) was already started by the user \u{2014} it's no longer pending, so there is "
                    + "nothing to withdraw. Continue your current work.")
            case .dismissed:
                return .text("Task \(id) was already dismissed \u{2014} the chip is no longer shown. Do not re-flag it.")
            case .sentHere:
                return .text("The user asked for task \(id) to be done here, in this conversation \u{2014} it's no longer "
                    + "pending, so there is nothing to withdraw.")
            }
        default:
            return .error("Unknown tool: \(tool)")
        }
    }
}
