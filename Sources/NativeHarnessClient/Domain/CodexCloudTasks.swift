import Foundation

struct CodexCloudTask: Identifiable, Equatable, Sendable {
    enum Status: String, Equatable, Sendable {
        case pending, ready, applied, error
    }

    let id: String
    let title: String
    let status: Status?
    let updatedAt: Date?
    let environment: String?
    let url: URL
}

enum CodexCloudTasks {
    static let pageSize = 20
    static let pageLimit = 5
    static let disclosureKey = "cloud"

    struct Binary: Equatable, Sendable {
        let path: String
        let modified: Date?
        let size: Int?

        var isKnown: Bool { modified != nil || size != nil }

        @concurrent static func of(_ executable: URL) async -> Binary {
            let resolved = executable.resolvingSymlinksInPath()
            let values = try? resolved.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return Binary(path: resolved.nativePath, modified: values?.contentModificationDate, size: values?.fileSize)
        }
    }

    struct Listing {
        var command: @Sendable (CLICommand) async -> CLICommandResult = { await CLIProcess.run($0) }
        var unsupported: Binary?
    }

    static func isUnsupported(_ result: CLICommandResult) -> Bool {
        guard result.exitCode == 2 else { return false }
        let text = (result.stderr + "\n" + result.stdout).lowercased()
        return (text.contains("unrecognized subcommand") || text.contains("unknown subcommand")) && text.contains("cloud")
    }

    static func arguments(cursor: String?) -> [String] {
        ["cloud", "list", "--json", "--limit", String(pageSize)] + (cursor.map { ["--cursor", $0] } ?? [])
    }

    static func page(from output: String) -> (tasks: [CodexCloudTask], cursor: String?)? {
        guard let data = output.data(using: .utf8),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              let tasks = value["tasks"]?.arrayValue else { return nil }
        let cursor = value["cursor"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        return (tasks.compactMap(task), cursor)
    }

    private static func task(_ value: JSONValue) -> CodexCloudTask? {
        guard let id = value["id"]?.stringValue, isTaskID(id),
              let title = value["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        let environment = value["environment_label"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        return CodexCloudTask(
            id: id,
            title: SessionTitleProjection.normalizedProviderTitle(title) ?? title,
            status: value["status"]?.stringValue.flatMap(CodexCloudTask.Status.init(rawValue:)),
            updatedAt: value["updated_at"]?.stringValue.flatMap(date),
            environment: environment?.isEmpty == false ? environment : nil,
            url: pageURL(value["url"]?.stringValue, id: id))
    }

    private static func isTaskID(_ id: String) -> Bool {
        id.wholeMatch(of: /[A-Za-z0-9_-]{1,128}/) != nil
    }

    static func pageURL(_ listed: String?, id: String) -> URL {
        if let listed, let url = URL(string: listed), url.scheme == "https",
           url.host() == "chatgpt.com", url.user == nil, url.password == nil, url.port == nil,
           url.path(percentEncoded: false) == "/codex/tasks/" + id {
            return url
        }
        return URL(string: "https://chatgpt.com/codex/tasks/" + id)!
    }

    static func date(_ text: String) -> Date? {
        let whole = text.replacing(/\.\d+/, with: "", maxReplacements: 1)
        return try? Date(whole, strategy: .iso8601)
    }
}
