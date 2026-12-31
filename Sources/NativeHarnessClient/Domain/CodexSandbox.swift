import Foundation

enum CodexSandboxMode: String, Equatable, Sendable {
    case elevated
    case unelevated
}

enum CodexSandboxReadiness: String, Equatable, Sendable {
    case ready
    case notConfigured
    case updateRequired
}

struct CodexSandboxChoice: Equatable, Sendable {
    private static let largestFile = 1_048_576
    let mode: CodexSandboxMode?
    let fileDate: Date?

    static func read(home: URL) -> CodexSandboxChoice {
        let file = home.appending(path: "config.toml")
        let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let size = values?.fileSize, size < largestFile, let text = try? String(contentsOf: file, encoding: .utf8) else {
            return CodexSandboxChoice(mode: nil, fileDate: values?.contentModificationDate)
        }
        return CodexSandboxChoice(mode: mode(in: TOMLStringTables.parse(text)), fileDate: values?.contentModificationDate)
    }

    static func mode(in tables: [String: [String: String]]) -> CodexSandboxMode? {
        (tables["windows"]?["sandbox"] ?? tables[""]?["windows.sandbox"]).flatMap(CodexSandboxMode.init(rawValue:))
    }
}

extension CodexRunLocation {
    var needsSandbox: Bool {
        switch self {
        case .askForApproval, .approveForMe, .readOnly: true
        case .dangerFullAccess, .custom: false
        }
    }
}
