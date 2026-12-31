import Foundation

enum ClaudeFolderTrust {
    static let errorLineLimit = 4_096
    static let activityID = "yardlet-untrusted-folder"
    private static let frameType = "untrusted_folder"

    static func skipsAllowRules(_ line: Data) -> Bool {
        let words = String(decoding: line, as: UTF8.self)
        return words.contains("permissions.allow ") && words.contains("this workspace has not been trusted")
    }

    static func frame(_ line: Data) -> ClaudeRawFrame {
        ClaudeRawFrame(value: .object(["type": .string(frameType)]), data: line)
    }

    static func isFrame(_ value: JSONValue) -> Bool { value["type"]?.stringValue == frameType }

    static func notice(accountFolder: String? = nil) -> HarnessActivity {
        HarnessActivity(
            id: activityID, kind: CodexNoticeItem.itemType,
            title: L10n.string("Claude Code doesn't use this project's allow rules, because this folder isn't trusted yet."),
            detail: accountFolder.map {
                L10n.format("This account remembers trusted folders on its own. In a terminal, set CLAUDE_CONFIG_DIR to %@, run “claude” once in this folder and accept its question about trust.", $0)
            } ?? L10n.string("Run “claude” once in a terminal in this folder and accept its question about trust.")
        )
    }
}
