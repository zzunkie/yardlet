import Foundation

struct ConnectorLocalBridge: Identifiable, Equatable, Sendable {
    struct Plugin: Equatable, Sendable {
        var manifest: String
        var arguments: [String]
    }

    var id: String
    var name: String
    var command: String
    var arguments: [String]
    var plugin: Plugin?

    static let hermes = ConnectorLocalBridge(
        id: "hermes-mcp", name: "Hermes Agent", command: "hermes", arguments: ["mcp", "serve"],
        plugin: Plugin(manifest: ".hermes/plugins/mcp-serve/plugin.yaml", arguments: ["mcp-serve"]))
    static let openClaw = ConnectorLocalBridge(
        id: "openclaw-mcp", name: "OpenClaw", command: "openclaw", arguments: ["mcp", "serve"])

    static let all = [hermes, openClaw]

    var summary: String {
        switch id {
        case Self.hermes.id: L10n.string("Your Hermes conversations and channels")
        default: L10n.string("Conversations routed through your OpenClaw Gateway")
        }
    }

    func arguments(home: URL, fileManager: FileManager = .default) -> [String] {
        guard let plugin,
              fileManager.fileExists(atPath: home.appending(path: plugin.manifest).path(percentEncoded: false)) else { return arguments }
        return plugin.arguments
    }

    func draft(executable: URL, home: URL, fileManager: FileManager = .default) -> ConnectorProgramDraft {
        let path = executable.nativePath
        let homePath = home.nativePath
        let separator = ExecutableLookup.current.isWindows ? "\\" : "/"
        let base = homePath.hasSuffix(separator) ? homePath : homePath + separator
        let shown = path.hasPrefix(base) ? "~\(separator)" + path.dropFirst(base.count) : path
        return .imported(name: name, place: shown,
                         launch: NativeMCPLaunch(command: command, arguments: arguments(home: home, fileManager: fileManager),
                                                 environment: [:]))
    }

    func isAdded(among connectors: [ConnectorRecord]) -> Bool {
        connectors.contains { record in
            guard let program = record.program, program.runtime == .command else { return false }
            return ExecutableLookup.current.programName(of: program.program) == command
        }
    }

    static func installed(locate: (String) -> URL?, home: URL, connected: [ConnectorRecord],
                          fileManager: FileManager = .default) -> [(bridge: ConnectorLocalBridge, draft: ConnectorProgramDraft)] {
        all.compactMap { bridge in
            guard !bridge.isAdded(among: connected), let executable = locate(bridge.command) else { return nil }
            return (bridge, bridge.draft(executable: executable, home: home, fileManager: fileManager))
        }
    }
}
