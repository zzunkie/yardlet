import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsHostScheduleTests: XCTestCase {
    private var requests: [RemoteRequest] = []
    private var answer: (RemoteRequest) -> RemoteResponse = { _ in RemoteResponse(re: "1") }

    private func offered(permission: String = "ask") -> RemoteResponse {
        var response = RemoteResponse(re: "1")
        response.harness = "codex"
        response.harnesses = [.init(harness: "codex", harnessName: "Codex"), .init(harness: "claude-code", harnessName: "Claude Code")]
        let ask = RemoteSetting.Confirmation(title: "Skip?", message: "Everything runs.", button: "Skip")
        response.settings = [
            RemoteSetting(id: "model", name: "Model", value: "a", choices: [.init(value: "a", name: "A"), .init(value: "b", name: "B")],
                          role: "model"),
            RemoteSetting(id: "effort", name: "Effort", value: "low",
                          choices: [.init(value: "low", name: "Low"), .init(value: "high", name: "High")], role: "effort"),
            RemoteSetting(id: "permission", name: "Permission", value: permission,
                          choices: [.init(value: "ask", name: "Ask"), .init(value: "all", name: "All", confirm: ask)],
                          role: "permission"),
        ]
        return response
    }

    private func options(existing: ScheduledTask? = nil) -> RemoteScheduleOptions {
        RemoteScheduleOptions(existing: existing, ask: { [weak self] request in
            self?.requests.append(request)
            return self?.answer(request) ?? RemoteResponse(re: "1", ok: false)
        }, explain: { $0?.message ?? "" })
    }

    private func sent(_ request: RemoteRequest?) -> (project: String?, harness: String?, settings: [String: String], account: String?)? {
        guard case let .scheduledTaskOptions(project, harness, settings, _, account)? = request else { return nil }
        return (project, harness, settings, account)
    }

    func testAnUnchosenHarnessComesFromTheHostWithoutAskingAgain() async {
        answer = { [offer = offered()] _ in offer }
        let options = options()
        var target = RemoteScheduleOptions.Target(place: .chat, harness: nil, accountID: nil)
        let found = await options.follow(target)
        XCTAssertEqual(found, .init(harness: .codex, startsInNewWorktree: false))
        XCTAssertEqual(sent(requests.first)?.project, RemoteTaskProjection.chatsProjectID)
        target.harness = .codex
        XCTAssertTrue(options.isCurrent(target))
        let again = await options.follow(target)
        XCTAssertNil(again)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(options.picks, ["model": "a", "effort": "low", "permission": "ask"])
        XCTAssertNil(options.question)
    }

    func testAnotherModelForgetsTheEffortAndAsksTheHostAgain() async {
        answer = { [offer = offered()] _ in offer }
        let options = options(), project = UUID()
        let target = RemoteScheduleOptions.Target(place: .project(project), harness: .codex, accountID: "work")
        _ = await options.follow(target)
        options.choose("effort", "high", for: target)
        XCTAssertFalse(options.isCurrent(target))
        options.choose("model", "b", for: target)
        _ = await options.follow(target)
        XCTAssertEqual(sent(requests.last)?.settings, ["model": "b"])
        XCTAssertEqual(sent(requests.last)?.project, project.uuidString)
        XCTAssertEqual(sent(requests.last)?.account, "work")
        XCTAssertTrue(options.isCurrent(target))
        options.forgetSettings()
        XCTAssertEqual(options.picks["model"], "a")
    }

    func testPermissionsThatAskCountOnlyForWhatWasShown() async {
        answer = { [offer = offered()] _ in offer }
        let options = options(), target = RemoteScheduleOptions.Target(place: .chat, harness: .codex, accountID: nil)
        _ = await options.follow(target)
        options.choose("permission", "all", for: target)
        XCTAssertFalse(options.hasConsent)
        _ = await options.follow(target)
        XCTAssertEqual(options.question?.title, "Skip?")
        XCTAssertTrue(options.hasConsent)
        options.choose("effort", "high", for: target)
        _ = await options.follow(target)
        XCTAssertFalse(options.hasConsent)
        XCTAssertNotNil(options.question)
    }

    func testASavedScheduleStartsWithItsOwnChoices() async throws {
        var schedule = ScheduleDraft(now: Date(), harness: .claudeCode).schedule(projects: [], existing: nil, now: Date())
        var choice = NewTaskModelChoice(model: "b")
        choice.effort = "high"
        choice.permissionMode = "all"
        schedule.destination.modelChoice = choice
        answer = { [offer = offered()] _ in offer }
        let options = options(existing: schedule)
        let target = RemoteScheduleOptions.Target(place: .chat, harness: .claudeCode, accountID: nil)
        let found = await options.follow(target)
        XCTAssertEqual(found, .init(harness: .claudeCode))
        XCTAssertFalse(options.isCurrent(target))
        _ = await options.follow(target)
        XCTAssertEqual(sent(requests.last)?.settings, ["model": "b", "effort": "high", "permission": "all"])
        XCTAssertTrue(options.isCurrent(target))
        XCTAssertNotNil(options.question)
        XCTAssertFalse(options.hasConsent)
    }

    func testARefusalIsSaidOnceAndALostConnectionAsksAgain() async {
        answer = { _ in RemoteResponse(re: "1", ok: false, error: RemoteError(.notAllowed, "no")) }
        let options = options(), target = RemoteScheduleOptions.Target(place: .chat, harness: .codex, accountID: nil)
        _ = await options.follow(target)
        _ = await options.follow(target)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(options.problem, "no")
        options.disconnected()
        XCTAssertNil(options.problem)
        answer = { [offer = offered()] _ in offer }
        _ = await options.follow(target)
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(options.isCurrent(target))
    }
}
