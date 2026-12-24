import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsStartRuleTests: XCTestCase {
    func testATaskStartsOnlyOnAnAccountThatCanBeUsed() {
        func canStart(_ state: RemoteAccount.State?) -> Bool {
            var account = RemoteAccount(id: AccountChoice.nativeID(for: .claudeCode), name: "own@example.test")
            account.harness = HarnessKind.claudeCode.rawValue
            account.state = state
            account.defaultSelected = true
            let store = ProviderConnectionStore()
            store.applyRemoteAccounts([account], picksNewTaskAccount: false)
            return store.canStartNewTask(on: .claudeCode)
        }
        XCTAssertTrue(canStart(nil))
        XCTAssertTrue(canStart(.signedIn))
        XCTAssertTrue(canStart(.signedOut))
        XCTAssertFalse(canStart(.actionRequired))
        XCTAssertFalse(canStart(.paymentRequired))
        XCTAssertFalse(canStart(.unavailable))
    }

    func testAModelWithoutPicturesRefusesAttachedOnes() {
        let picture = CodexComposerDraft(inputs: [.text("Look"), .localImage(URL(filePath: "C:/made-up/picture.png"))])
        let words = CodexComposerDraft(inputs: [.text("Look")])
        func refusal(_ takesImages: Bool?, _ draft: CodexComposerDraft) -> String? {
            HarnessComposerInputPolicy(harness: .openCode, negotiatedImageInput: takesImages).imageRefusal(for: draft)
        }
        XCTAssertEqual(refusal(false, picture),
                       L10n.format("%@ cannot send this attachment. Remove it to send the message.", HarnessKind.openCode.displayName))
        XCTAssertNil(refusal(false, words))
        XCTAssertNil(refusal(true, picture))
        XCTAssertNil(refusal(nil, picture))
    }
}
