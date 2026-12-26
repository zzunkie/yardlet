import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsSignInRecoveryTests: XCTestCase {
    private let folder = URL(filePath: "C:/work/shop", directoryHint: .isDirectory)
    private let work = ProviderConnection(id: "work", name: "Work", harness: .codex, providerID: nil,
                                          homePath: "C:/work/accounts/one", credentialSelector: nil)

    private func store(_ states: [(id: String, harness: HarnessKind, state: RemoteAccount.State)]) -> ProviderConnectionStore {
        let store = ProviderConnectionStore()
        store.defaultLoginEnvironment = ["CODEX_HOME": "C:/work/accounts/own"]
        store.applyRemoteAccounts(states.map { entry in
            var account = RemoteAccount(id: entry.id, name: "\(entry.id)@example.test")
            account.harness = entry.harness.rawValue
            account.state = entry.state
            return account
        }, picksNewTaskAccount: false)
        return store
    }

    private func task(_ status: SessionStatus, completion: SessionCompletionState = .none) -> SessionRecord {
        SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: folder, title: "Badges", status: status,
                      providerSessionID: "0000aaaa-0000-0000-0000-000000000001", completionState: completion, connection: work)
    }

    func testAFailedTaskAsksForItsOwnAccountAndOffersOneThatIsSignedIn() throws {
        let own = AccountChoice.nativeID(for: .codex)
        let accounts = store([(own, .codex, .signedIn), ("work", .codex, .signedOut)])
        let recovery = try XCTUnwrap(accounts.signInRecovery(for: task(.failed)))
        XCTAssertEqual(recovery.account.id, "work")
        XCTAssertEqual(recovery.other?.id, own)
        XCTAssertEqual(accounts.signInRecovery(for: task(.completed, completion: .failed)), recovery)
        XCTAssertNil(accounts.signInRecovery(for: task(.running)))
    }

    func testAnAccountThatIsSignedInAsksForNothing() {
        let accounts = store([(AccountChoice.nativeID(for: .codex), .codex, .signedIn), ("work", .codex, .signedIn)])
        XCTAssertNil(accounts.signInRecovery(for: task(.failed)))
    }

    func testAnAccountThatCannotGoOnIsNotOffered() throws {
        let accounts = store([(AccountChoice.nativeID(for: .codex), .codex, .signedOut), ("work", .codex, .signedOut),
                              (AccountChoice.nativeID(for: .claudeCode), .claudeCode, .signedIn)])
        let recovery = try XCTUnwrap(accounts.signInRecovery(for: task(.failed)))
        XCTAssertEqual(recovery.account.id, "work")
        XCTAssertNil(recovery.other)
    }
}
