import Foundation
import Observation

struct YardletInstructionsDelivery: Hashable, Sendable {
    let text: String
}

enum YardletInstructionsRoute: String, CaseIterable, Sendable {
    case claudeAppendSystemPrompt
    case codexDeveloperInstructions
    case grokSessionRules
    case piAppendSystemPrompt
    case antigravitySystemPrompt

    static func route(for harness: HarnessKind) -> YardletInstructionsRoute? {
        switch harness {
        case .claudeCode: .claudeAppendSystemPrompt
        case .codex: .codexDeveloperInstructions
        case .grokBuild: .grokSessionRules
        case .pi: .piAppendSystemPrompt
        case .antigravityCLI: .antigravitySystemPrompt
        default: nil
        }
    }

    static var unsupportedHarnesses: [HarnessKind] {
        HarnessCatalog.builtIns.map(\.id).filter { route(for: $0) == nil }
    }
}

protocol HarnessYardletInstructionsConfiguring: Actor {
    func setYardletInstructions(_ instructions: YardletInstructionsDelivery?, for localSessionID: UUID) async
}

enum YardletInstructionsLaunch {
    static func combined(global: String, project: String?) -> String? {
        let parts = [global, project ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    static let longestDirectText = 8_000

    static func claudeArguments(_ text: String?, file: String? = nil) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        if let file { return ["--append-system-prompt-file", file] }
        return ["--append-system-prompt=\(text)"]
    }

    static func codexDeveloperInstructions(configured: String?, yardlet: String) -> String {
        guard let configured = configured?.trimmingCharacters(in: .whitespacesAndNewlines),
              !configured.isEmpty else { return yardlet }
        return configured + "\n\n" + yardlet
    }

    static func grokSessionMeta(_ text: String?) -> JSONValue? {
        guard let text, !text.isEmpty else { return nil }
        return .object(["rules": .string(text)])
    }

    static func antigravitySessionMeta(_ text: String?) -> JSONValue? {
        guard let text, !text.isEmpty else { return nil }
        return .object(["antigravity": .object(["systemPrompt": .object(["append": .string(text)])])])
    }

    static let piAgentDirectoryVariable = "PI_CODING_AGENT_DIR"

    static func piArguments(_ text: String?, file: String? = nil, workspaceURL: URL, environment: [String: String],
                            homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
                            fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [String] {
        guard let text, !text.isEmpty else { return [] }
        let project = workspaceURL.standardizedFileURL.appending(path: ".pi/APPEND_SYSTEM.md").path(percentEncoded: false)
        guard !fileExists(project) else { return [] }
        let agentDirectory: URL
        if let configured = environment[piAgentDirectoryVariable], !configured.isEmpty {
            agentDirectory = URL(filePath: NSString(string: configured).expandingTildeInPath, directoryHint: .isDirectory)
        } else {
            agentDirectory = homeURL.appending(path: ".pi/agent", directoryHint: .isDirectory)
        }
        let global = agentDirectory.appending(path: "APPEND_SYSTEM.md").standardizedFileURL.programPath
        var arguments: [String] = []
        if fileExists(global) { arguments += ["--append-system-prompt", global] }
        return arguments + ["--append-system-prompt", file ?? text]
    }
}

@MainActor
@Observable
final class YardletInstructionsStore {
    static let enabledKey = "Yardlet.instructions.enabled"
    static let disabledProjectsKey = "Yardlet.instructions.disabledProjects"
    static let retiredSeededKey = "Yardlet.instructions.seeded"

    var text: String {
        didSet {
            guard text != oldValue else { return }
            Self.write(text, to: sourceURL)
        }
    }

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
        }
    }

    private(set) var projectTexts: [UUID: String]
    private(set) var disabledProjects: Set<UUID>

    @ObservationIgnored let directory: URL
    @ObservationIgnored private let defaults: UserDefaults

    var sourceURL: URL { directory.appending(path: "instructions.md") }
    var projectsDirectory: URL { directory.appending(path: "projects", directoryHint: .isDirectory) }

    func projectFileURL(for projectID: UUID) -> URL {
        projectsDirectory.appending(path: "\(projectID.uuidString.lowercased()).md")
    }

    init(directory: URL, defaults: UserDefaults = .yardlet) {
        self.directory = directory
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        text = Self.read(directory.appending(path: "instructions.md")) ?? ""
        defaults.removeObject(forKey: Self.retiredSeededKey)
        disabledProjects = Set(((defaults.object(forKey: Self.disabledProjectsKey) as? [String]) ?? []).compactMap(UUID.init(uuidString:)))
        var texts: [UUID: String] = [:]
        let folder = directory.appending(path: "projects", directoryHint: .isDirectory)
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "md" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let saved = Self.read(file) else { continue }
            texts[id] = saved
        }
        projectTexts = texts
    }

    static func live() -> YardletInstructionsStore {
        YardletInstructionsStore(directory: FileManager.default.homeDirectoryForCurrentUser
            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
            .appending(path: "instructions", directoryHint: .isDirectory))
    }

    func projectText(for projectID: UUID) -> String { projectTexts[projectID] ?? "" }

    func setProjectText(_ value: String, for projectID: UUID) {
        guard projectText(for: projectID) != value else { return }
        let url = projectFileURL(for: projectID)
        if value.isEmpty {
            projectTexts.removeValue(forKey: projectID)
            Self.write(nil, to: url)
        } else {
            projectTexts[projectID] = value
            Self.write(value, to: url)
        }
    }

    func isDisabled(forProject projectID: UUID) -> Bool { disabledProjects.contains(projectID) }

    func setDisabled(_ disabled: Bool, forProject projectID: UUID) {
        guard isDisabled(forProject: projectID) != disabled else { return }
        if disabled { disabledProjects.insert(projectID) } else { disabledProjects.remove(projectID) }
        defaults.set(disabledProjects.map { $0.uuidString }.sorted(), forKey: Self.disabledProjectsKey)
    }

    func delivery(forProject projectID: UUID?, routing: String? = nil) -> YardletInstructionsDelivery? {
        guard isEnabled else { return nil }
        if let projectID, isDisabled(forProject: projectID) { return nil }
        guard let text = YardletInstructionsLaunch.combined(
            global: text, project: projectID.map(projectText(for:))) else {
            return routing.flatMap { YardletInstructionsLaunch.combined(global: $0, project: nil) }
                .map(YardletInstructionsDelivery.init(text:))
        }
        return YardletInstructionsDelivery(text: YardletInstructionsLaunch.combined(global: text, project: routing) ?? text)
    }

    private static func read(_ url: URL) -> String? {
        try? StateFile.read(url) { data in
            guard let text = String(data: data, encoding: .utf8) else {
                throw CocoaError(.fileReadInapplicableStringEncoding)
            }
            return text
        }
    }

    private static func write(_ text: String?, to url: URL) {
        StateFile.save(url) { text.map { Data($0.utf8) } }
    }
}
