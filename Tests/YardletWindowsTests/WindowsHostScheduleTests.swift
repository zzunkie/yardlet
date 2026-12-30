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

    private func older(_ name: String, enabled: Bool, status: String? = nil, outcome: RemoteSchedule.Run.Outcome? = nil,
                       task: String? = nil, canResume: Bool? = nil) -> RemoteSchedule {
        RemoteSchedule(id: UUID().uuidString, name: name, when: "Every day at 9:00", enabled: enabled, status: status,
                       projectName: "Website", harnessName: "Codex",
                       lastRun: outcome.map { .init(at: 1_700_000_000_000, outcome: $0, taskId: task, line: "What the host says") },
                       canResume: canResume)
    }

    func testAnOlderHostsSchedulesStandWhereItsOwnListHasThem() throws {
        let next = older("Next", enabled: true), paused = older("Paused", enabled: false, canResume: true)
        let stopped = older("Stopped", enabled: false, outcome: .failed, canResume: true)
        let done = older("Done", enabled: false, outcome: .started, canResume: false)
        let failed = older("Failed", enabled: false, outcome: .failed, canResume: false)
        let all = [next, paused, stopped, done, failed]
        for schedule in all {
            let standIn = try XCTUnwrap(schedule.standIn)
            XCTAssertEqual(standIn.id.uuidString, schedule.id)
            XCTAssertEqual(ScheduleListSections.section(of: standIn), schedule.section, schedule.name)
            XCTAssertEqual(standIn.canResume, schedule.canResume == true, schedule.name)
            XCTAssertEqual(standIn.destination.harness, .codex)
        }
        XCTAssertEqual(all.compactMap(\.standIn).filter(\.hasStoppedItself).map(\.name), ["Stopped"])
        var broken = next
        broken.id = "not one of ours"
        XCTAssertNil(broken.standIn)
    }

    func testAnOlderHostsScheduleIsShownInTheHostsWords() throws {
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "C:/work", directoryHint: .isDirectory),
                                    runtimeExecutableURL: URL(filePath: "C:/bin/agent.exe"), title: "Weekly notes")
        let schedule = older("Notes", enabled: false, status: "Off", outcome: .failed, task: session.id.uuidString, canResume: true)
        let standIn = try XCTUnwrap(schedule.standIn)
        let list = ScheduleSource.State(schedules: [standIn], canEdit: false, older: [standIn.id: schedule])
        let source = ScheduleSource(read: { list }, nextRun: { _ in nil }, titles: { _ in [:] }, context: { .init() },
                                    runNow: { _ in }, setEnabled: { _, _ in }, delete: { _, _ in })
        let rows = ScheduleListRows.entries(list, sections: ScheduleListSections([standIn], nextRun: source.nextRun), source: source,
                                            selection: nil, expanded: [.off])
        guard case let .schedule(row) = rows.last?.row else { return XCTFail("The schedule is not listed") }
        XCTAssertEqual(row.line, "Off")
        XCTAssertFalse(row.canEdit)
        func parts(_ task: @escaping (UUID) -> SessionRecord?) -> [KeyedRows<ScheduleDetailPage.Part>.Entry] {
            ScheduleDetailPage.parts(standIn, .init(
                schedule: standIn, hasSchedules: true, isLoading: false, problem: nil, nextRun: nil, isStarting: false,
                canEdit: false, canDelete: false, canImport: false, now: .now, calendar: Calendar(identifier: .gregorian),
                context: ScheduledTaskContext(task: task), older: schedule, elsewhere: "Elsewhere"))
        }
        let shown = parts { $0 == session.id ? session : nil }
        XCTAssertEqual(shown.map(\.id), ["notice", "details", "runs", "elsewhere"])
        XCTAssertEqual(shown.first?.row, .notice(.init(kind: .stopped, text: "What the host says")))
        guard case let .runs(days) = shown[2].row, let run = days.first?.runs.first else { return XCTFail("The run is missing") }
        XCTAssertEqual([run.title, run.detail], ["Weekly notes", "What the host says"])
        XCTAssertEqual(run.taskID, session.id)
        guard case let .runs(gone) = parts({ _ in nil })[2].row else { return XCTFail("The run is missing") }
        XCTAssertEqual(gone.first?.runs.first?.title, "What the host says")
        XCTAssertNil(gone.first?.runs.first?.taskID)
    }

    func testAChoiceThatWentIsDroppedAndTheChoicesAreReadAgain() async {
        for reason in [nil, RemoteRefusal.setting] {
            requests = []
            answer = { [offer = offered()] _ in offer }
            let options = options(), target = RemoteScheduleOptions.Target(place: .chat, harness: .codex, accountID: nil)
            _ = await options.follow(target)
            options.choose("effort", "high", for: target)
            answer = { [offer = offered()] request in
                guard case let .scheduledTaskOptions(_, _, settings, _, _) = request, settings.isEmpty else {
                    return RemoteResponse(re: "1", ok: false, error: RemoteError(.notAllowed, "gone", reason: reason))
                }
                return offer
            }
            _ = await options.follow(target)
            XCTAssertEqual(requests.map { sent($0)?.settings }, [[:], ["effort": "high"], [:]])
            XCTAssertTrue(options.isCurrent(target))
            XCTAssertEqual(options.problem, "gone")
            XCTAssertEqual(options.picks["effort"], "low")
            XCTAssertFalse(options.hasPicked)
            _ = await options.follow(target)
            XCTAssertEqual(requests.count, 3)
            options.choose("model", "b", for: target)
            answer = { [offer = offered()] _ in offer }
            _ = await options.follow(target)
            XCTAssertNil(options.problem)
        }
    }

    func testOnlyTheChoiceThatWentIsDropped() async {
        answer = { [offer = offered()] _ in offer }
        let options = options(), target = RemoteScheduleOptions.Target(place: .chat, harness: .codex, accountID: nil)
        _ = await options.follow(target)
        options.choose("model", "b", for: target)
        options.choose("effort", "high", for: target)
        options.choose("permission", "all", for: target)
        requests = []
        answer = { [offer = offered()] request in
            guard case let .scheduledTaskOptions(_, _, settings, _, _) = request,
                  let gone = ["model", "effort"].first(where: { settings[$0] != nil }) else { return offer }
            return RemoteResponse(re: "1", ok: false, error: RemoteError(.notAllowed, "\(gone) is gone", reason: .setting, setting: gone))
        }
        _ = await options.follow(target)
        XCTAssertEqual(requests.map { sent($0)?.settings },
                       [["model": "b", "effort": "high", "permission": "all"], ["effort": "high", "permission": "all"],
                        ["permission": "all"]])
        XCTAssertTrue(options.isCurrent(target))
        XCTAssertEqual(options.picks, ["model": "a", "effort": "low", "permission": "all"])
        XCTAssertEqual(options.problem, "model is gone")
        XCTAssertTrue(options.hasPicked)
        XCTAssertFalse(options.hasConsent)
        XCTAssertNotNil(options.question)
    }

    func testARefusedAccountIsAskedForOnlyOnceAndKeepsTheChoices() async {
        answer = { [offer = offered()] _ in offer }
        let options = options()
        var target = RemoteScheduleOptions.Target(place: .chat, harness: .codex, accountID: nil)
        _ = await options.follow(target)
        options.choose("effort", "high", for: target)
        target.accountID = "work"
        answer = { _ in RemoteResponse(re: "1", ok: false, error: RemoteError(.notAllowed, "no account", reason: .account)) }
        _ = await options.follow(target)
        _ = await options.follow(target)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(options.problem, "no account")
        XCTAssertEqual(options.picks["effort"], "high")
    }

    func testChoicesReadAgainAreAskedForWithTheSamePicks() async {
        answer = { [offer = offered()] _ in offer }
        let options = options(), target = RemoteScheduleOptions.Target(place: .chat, harness: .codex, accountID: nil)
        _ = await options.follow(target)
        options.choose("effort", "high", for: target)
        _ = await options.follow(target)
        options.readAgain()
        XCTAssertFalse(options.isCurrent(target))
        _ = await options.follow(target)
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(sent(requests.last)?.settings, ["effort": "high"])
        XCTAssertTrue(options.isCurrent(target))
        XCTAssertNil(options.problem)
    }

    func testAScheduleKeepsAModelTheListNoLongerHas() throws {
        let nowhere = FileManager.default.temporaryDirectory.appending(path: "yardlet-none-\(UUID().uuidString)")
        let catalogs = HarnessModelCatalogStore(locations: HarnessModelSettingsLocations(
            claudeConfigDirectory: nowhere, codexHome: nowhere, codexYardletHome: nowhere), environment: [:])
        catalogs.recordClaude([HarnessModelOption(value: "fixture-new", name: "New", effortLevels: ["low", "high"])], for: nil)
        for harness in [HarnessKind.claudeCode, .codex] {
            let start = NewTaskModelChoice(model: "fixture-old")
            func chosen(_ picks: [String: String]) -> Result<NewTaskModelChoice?, RemoteError> {
                AppModelRemoteBridge.choosingSchedule(picks, harness: harness, from: start, catalogs: catalogs,
                                                      connection: nil, folder: nil)
            }
            let shown = AppModelRemoteBridge.scheduleSettings(ComposerSessionOptionsProjection.newTask(
                harness: harness, choice: start, catalogs: catalogs, connection: nil, workspaceURL: nil))
            XCTAssertEqual(shown.first { $0.id == "model" }?.value, "fixture-old")
            let kept = try chosen(Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0.value) })).get()
            XCTAssertEqual(kept?.model, "fixture-old")
            guard case let .failure(error) = chosen(["model": "fixture-other"]) else {
                XCTFail("A model that isn't listed was taken")
                continue
            }
            XCTAssertEqual(error, RemoteError(.notAllowed, error.message, reason: .setting, setting: "model"))
        }
        let next = try AppModelRemoteBridge.choosingSchedule(
            ["model": "fixture-new", "effort": "high"], harness: .claudeCode, from: NewTaskModelChoice(model: "fixture-old"),
            catalogs: catalogs, connection: nil, folder: nil).get()
        XCTAssertEqual(next?.model, "fixture-new")
        XCTAssertEqual(next?.effort, "high")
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
