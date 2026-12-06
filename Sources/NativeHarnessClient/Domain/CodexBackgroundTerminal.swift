import Foundation

struct CodexBackgroundTerminal: Equatable, Identifiable, Sendable {
    let processID: String
    let itemID: String
    let command: String
    let workspacePath: String

    var id: String { processID }

    init(processID: String, itemID: String, command: String, workspacePath: String) {
        self.processID = processID
        self.itemID = itemID
        self.command = command
        self.workspacePath = workspacePath
    }

    init?(json: JSONValue) {
        guard let processID = json["processId"]?.stringValue, !processID.isEmpty,
              let itemID = json["itemId"]?.stringValue,
              let command = json["command"]?.stringValue else { return nil }
        self.init(processID: processID, itemID: itemID, command: command,
                  workspacePath: json["cwd"]?.stringValue ?? "")
    }
}

protocol CodexBackgroundTerminalControlling: Actor {
    func backgroundTerminals(in session: HarnessSessionHandle) async throws -> [CodexBackgroundTerminal]
    func terminateBackgroundTerminal(processID: String, in session: HarnessSessionHandle) async throws
    func cleanBackgroundTerminals(in session: HarnessSessionHandle) async throws
}
