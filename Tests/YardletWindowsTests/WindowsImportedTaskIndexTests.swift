import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsImportedTaskIndexTests: XCTestCase {
    private func connection(_ id: String, _ harness: HarnessKind, home: String?) -> ProviderConnection {
        ProviderConnection(id: id, name: id, harness: harness, providerID: nil, homePath: home, credentialSelector: nil)
    }

    private func task(_ id: String?, _ harness: HarnessKind, on connection: ProviderConnection? = nil,
                      scope: SessionEnvironmentScope = .native) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: URL(filePath: "C:/found"),
                      runtimeExecutableURL: URL(filePath: "C:/cli.exe"), title: "Task", providerSessionID: id,
                      environmentScope: scope, connection: connection)
    }

    private func conversation(_ id: String, _ harness: HarnessKind) -> ImportableConversation {
        ImportableConversation(harness: harness, providerSessionID: id, title: "", workspaceURL: URL(filePath: "C:/found"),
                               updatedAt: Date(), isOpenElsewhere: false)
    }

    private func searched(_ tasks: [SessionRecord], _ conversation: ImportableConversation,
                          _ connection: ProviderConnection?) -> UUID? {
        tasks.first {
            $0.harness == conversation.harness && $0.environmentScope == .native
                && $0.providerSessionID?.lowercased() == conversation.providerSessionID.lowercased()
                && ($0.connection == connection
                    || (conversation.harness == .claudeCode && ClaudeConversationStorage.isShared($0.connection, connection)))
        }?.id
    }

    func testTheIndexFindsWhatASearchOfEveryTaskFound() {
        let codexTwo = connection("codex-2", .codex, home: "C:/codex-2")
        let claudeTwo = connection("claude-2", .claudeCode, home: "C:/claude-2")
        let claudeBeside = connection("claude-3", .claudeCode, home: "C:/claude-2")
        let tasks = [task(nil, .codex), task("", .codex), task("ABC", .codex, on: codexTwo), task("abc", .codex),
                     task("aBc", .codex), task("abc", .claudeCode, on: claudeTwo), task("ABC", .claudeCode),
                     task("own", .codex, scope: .yardlet), task("own", .codex), task("only", .codex, on: codexTwo),
                     task(nil, .claudeCode)]
        let index = ImportedTaskIndex(tasks)
        var found = 0
        for id in ["abc", "ABC", "", "own", "OWN", "only", "none"] {
            for harness in [HarnessKind.codex, .claudeCode, .openCode] {
                for account in [nil, codexTwo, claudeTwo, claudeBeside] {
                    let conversation = conversation(id, harness)
                    let expected = searched(tasks, conversation, account)
                    XCTAssertEqual(index.task(for: conversation, connection: account)?.id, expected,
                                   "\(id) \(harness.rawValue) \(account?.id ?? "-")")
                    if expected != nil { found += 1 }
                }
            }
        }
        XCTAssertGreaterThan(found, 8)
        XCTAssertEqual(index.task(for: conversation("abc", .codex), connection: nil)?.id, tasks[3].id)
        XCTAssertEqual(index.task(for: conversation("abc", .codex), connection: codexTwo)?.id, tasks[2].id)
        XCTAssertNil(ImportedTaskIndex([task(nil, .codex)]).task(for: conversation("", .codex), connection: nil))
    }
}
