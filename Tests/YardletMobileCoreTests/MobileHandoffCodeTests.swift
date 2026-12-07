import XCTest
import YardletMobileCore
import YardletRemote

final class MobileHandoffCodeTests: XCTestCase {
    private func task(_ attention: RemoteAttention = .waiting, kind: String? = "browserHandoff",
                      site: String? = "github.com") -> RemoteTask {
        var task = RemoteTask(id: "t", title: "", harness: "codex", harnessName: "Codex", projectId: nil,
                              attention: attention, pendingRequest: .input, lastActivityAt: 0)
        task.pendingKind = kind
        task.codeField = site.map(RemoteHandoffCodeField.init)
        return task
    }

    func testSiteOnlyForTheWaitingHandoffsTab() {
        let handed = RemoteBrowserTab(tabId: "a", requestId: "r1")
        XCTAssertEqual(MobileHandoffCode.site(task: task(), tab: handed, spent: []), "github.com")
        XCTAssertNil(MobileHandoffCode.site(task: task(), tab: RemoteBrowserTab(tabId: "b"), spent: []))
        XCTAssertNil(MobileHandoffCode.site(task: task(), tab: handed, spent: ["r1"]))
        XCTAssertNil(MobileHandoffCode.site(task: task(.active), tab: handed, spent: []))
        XCTAssertNil(MobileHandoffCode.site(task: task(kind: "approval"), tab: handed, spent: []))
        XCTAssertNil(MobileHandoffCode.site(task: task(site: " "), tab: handed, spent: []))
        XCTAssertNil(MobileHandoffCode.site(task: task(site: nil), tab: handed, spent: []))
    }

    func testSendsOnlyACodeOnceThePageShows() {
        XCTAssertTrue(MobileHandoffCode.canSend("482 913", pageShown: true, connected: true, sending: false))
        XCTAssertTrue(MobileHandoffCode.canSend("AB-12", pageShown: true, connected: true, sending: false))
        XCTAssertFalse(MobileHandoffCode.canSend("482913", pageShown: false, connected: true, sending: false))
        XCTAssertFalse(MobileHandoffCode.canSend("482913", pageShown: true, connected: false, sending: false))
        XCTAssertFalse(MobileHandoffCode.canSend("482913", pageShown: true, connected: true, sending: true))
        for text in ["123", "12345678901", "4829١٣", "48 29_13", String(repeating: " ", count: 61) + "1234"] {
            XCTAssertFalse(MobileHandoffCode.canSend(text, pageShown: true, connected: true, sending: false), text)
        }
    }

    func testRefusalsCloseTheFieldAndPassingTroubleKeepsIt() {
        let ok = RemoteResponse(re: "1")
        XCTAssertEqual(MobileHandoffCode.outcome(ok), .taken)
        XCTAssertEqual(MobileHandoffCode.outcome(.failure("1", RemoteError(.notAllowed))), .notTaken)
        XCTAssertEqual(MobileHandoffCode.outcome(.failure("1", RemoteError(.requestNotFound))), .gone)
        let busy = RemoteError(.busy)
        XCTAssertEqual(MobileHandoffCode.outcome(.failure("1", busy)), .retry(busy))
        XCTAssertFalse(MobileHandoffCode.outcome(.failure("1", RemoteError(.unavailable))).closesField)
        XCTAssertTrue(MobileHandoffCode.outcome(.failure("1", RemoteError(.notAllowed))).closesField)
    }
}
