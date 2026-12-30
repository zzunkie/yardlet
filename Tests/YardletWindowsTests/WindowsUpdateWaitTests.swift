import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsUpdateWaitTests: XCTestCase {
    private final class Source: AppUpdateSource, @unchecked Sendable {
        let currentVersion = "1.0.0"
        private(set) var applied: [AppUpdateRestart] = []
        func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome {
            .downloaded("1.1.0")
        }
        func applyPendingAfterExit(_ restart: AppUpdateRestart) -> String? {
            applied.append(restart)
            return "1.1.0"
        }
    }

    func testTheQuitQuestionNamesWhatIdleTasksStillRun() {
        let folder = URL(filePath: "C:/work", directoryHint: .isDirectory)
        let running = SessionRecord(harness: .codex, workspaceURL: folder, runtimeExecutableURL: folder, title: "Upload queue")
        let server = QuitBackgroundWork(taskID: UUID(), title: "Site", names: ["npm run dev", "localhost:3000"])
        let named = L10n.format("Quitting ends what these tasks still run in the background:\n%@",
                                "• Site: npm run dev, localhost:3000")
        let alone = QuitConfirmation(active: [], continuing: [], background: [server])
        XCTAssertEqual(alone.title, L10n.string("Background work is still running"))
        XCTAssertEqual(alone.message, named)
        XCTAssertEqual(alone.quitButton, L10n.string("Quit and stop active work"))
        let both = QuitConfirmation(active: [running], continuing: [running.id], background: [server])
        XCTAssertEqual(both.title, L10n.string("Active tasks are still running"))
        XCTAssertEqual(both.message, QuitConfirmation(active: [running], continuing: [running.id]).message + "\n\n" + named)
        XCTAssertEqual(both.quitButton, L10n.string("Quit and continue later"))
    }

    func testTheTerminalsCodexNamesJoinTheServersOfTheSameTask() {
        let codex = UUID(), claude = UUID(), other = UUID()
        let known = [QuitBackgroundWork(taskID: codex, title: "Codex", names: ["localhost:3000"]),
                     QuitBackgroundWork(taskID: claude, title: "Claude", names: ["npm test"])]
        let read = [QuitBackgroundWork(taskID: codex, title: "Codex", names: ["npm run dev", "localhost:3000"]),
                    QuitBackgroundWork(taskID: other, title: "Other", names: ["cargo watch"])]
        XCTAssertEqual(QuitBackgroundWork.merged(known, reading: read), [
            QuitBackgroundWork(taskID: codex, title: "Codex", names: ["localhost:3000", "npm run dev"]), known[1], read[1]
        ])
        XCTAssertEqual(QuitBackgroundWork.merged(known, reading: []), known)
    }

    func testADownloadedUpdateIsOfferedAndInstallsOnceWhenYardletEnds() async {
        let source = Source()
        let updater = WindowsUpdater(manager: source, log: { _ in })
        XCTAssertNil(updater.line)

        let outcome = await updater.check()
        XCTAssertEqual(outcome, .downloaded("1.1.0"))
        XCTAssertEqual(updater.line, .ready(build: "1.1.0"))

        updater.restart = .whileWatched
        updater.applyOnExit()
        updater.applyOnExit()
        XCTAssertEqual(source.applied, [.whileWatched])
        XCTAssertFalse(updater.leavesRestart)
    }

    func testARestartIsLeftToYardletWhenTheUpdateCannotBeHandedOver() {
        for (restart, isLeft) in [(AppUpdateRestart.none, false), (.whileWatched, true), (.unattended, true)] {
            let updater = WindowsUpdater(manager: SlowSource(told: []), log: { _ in })
            updater.restart = restart
            updater.applyOnExit()
            XCTAssertEqual(updater.leavesRestart, isLeft)
        }
    }

    private final class ToldSource: AppUpdateSource, @unchecked Sendable {
        private(set) var checks = 0
        let currentVersion: String
        var outcome: AppUpdateOutcome
        init(_ outcome: AppUpdateOutcome, currentVersion: String = "1.0.0") {
            (self.outcome, self.currentVersion) = (outcome, currentVersion)
        }
        func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome {
            checks += 1
            return outcome
        }
        func applyPendingAfterExit(_ restart: AppUpdateRestart) -> String? { "1.1.0" }
    }

    private func withRecord(_ body: @MainActor (UserDefaults) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-update-record-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(XCTUnwrap(WindowsPreferences.open(in: folder, movingFrom: UserDefaults(suiteName: "empty-\(UUID())")!)))
    }

    func testAFailedCheckIsTriedAgainSoonAFewTimes() async throws {
        let usual = AppUpdatePatience()
        XCTAssertEqual((0...6).map(usual.pause(afterFailures:)), [.seconds(14_400)]
            + Array(repeating: .seconds(900), count: 4) + Array(repeating: .seconds(14_400), count: 2))
        try await withRecord { defaults in
            let source = ToldSource(.failed("made-up reason"))
            let updater = WindowsUpdater(manager: source, patience: .init(forRetry: .milliseconds(5), forNext: .seconds(3_600)),
                                         record: UpdateRecord(defaults: defaults), log: { _ in })
            updater.start()
            await waitUntil { updater.automaticChecks == 5 }
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(source.checks, 5)
            updater.applyOnExit()
        }
    }

    func testTheLibrarysAnswersAreToldApart() {
        XCTAssertNil(VelopackManager.outcome(ofCheck: VelopackLibrary.updateAvailable, error: "x"))
        XCTAssertEqual(VelopackManager.outcome(ofCheck: VelopackLibrary.updateError, error: "x"), .failed("x"))
        XCTAssertEqual(VelopackManager.outcome(ofCheck: 1, error: "x"), AppUpdateOutcome.none)
        XCTAssertEqual(VelopackManager.outcome(ofCheck: 2, error: "x"), .failed(AppUpdateOutcome.nothingPublished))
    }

    func testAWeekWithoutAnAnswerIsTold() async throws {
        try await withRecord { defaults in
            let week = UpdateRecord.longSilence, source = ToldSource(.failed("made-up reason")), record = UpdateRecord(defaults: defaults)
            let updater = WindowsUpdater(manager: source, record: record, log: { _ in })
            @MainActor func check(firstFailed date: Date) async {
                defaults.set(date, forKey: UpdateRecord.failingKey)
                _ = await updater.check()
            }
            _ = await updater.check()
            XCTAssertNil(updater.silence, "The first failure after an answer, however long ago that was")
            await check(firstFailed: Date() - week + 3_600)
            XCTAssertNil(updater.silence)
            await check(firstFailed: Date() - week - 3_600)
            XCTAssertEqual(updater.silence?.contains("made-up reason"), true)
            await check(firstFailed: Date() + week)
            XCTAssertNil(updater.silence)
            XCTAssertNotNil(record.fail(at: Date() + week + 3_600), "A clock that was set back doesn't hide a silence")
            source.outcome = .none
            _ = await updater.check()
            XCTAssertNil(updater.silence)
            XCTAssertNil(defaults.object(forKey: UpdateRecord.failingKey))
        }
    }

    func testAnUpdateThatWasNotPutInPlaceIsToldOnce() async throws {
        try await withRecord { defaults in
            let record = UpdateRecord(defaults: defaults, folder: #"C:\apps\current"#)
            @MainActor func updater() -> WindowsUpdater { WindowsUpdater(manager: ToldSource(.none), record: record, log: { _ in }) }
            XCTAssertNil(record.takeNotInstalled(by: "1.0.0"))
            updater().applyOnExit()
            XCTAssertEqual(record.takeNotInstalled(by: "1.0.0"), "1.1.0")
            updater().applyOnExit()
            XCTAssertNil(record.takeNotInstalled(by: "1.1.0"), "It was put in place")
            XCTAssertNil(record.takeNotInstalled(by: "1.0.0"))
            record.handOver("1.1.0", from: "1.0.0")
            XCTAssertNil(record.takeNotInstalled(by: "1.2.0"), "Another version was installed by hand")
            record.handOver("1.1.0", from: "1.0.0")
            XCTAssertNil(UpdateRecord(defaults: defaults, folder: #"D:\other\current"#).takeNotInstalled(by: "1.0.0"), "Another copy")
            XCTAssertEqual(UpdateRecord(defaults: defaults, folder: #"c:\Apps\current"#).takeNotInstalled(by: "1.0.0"), "1.1.0")
            XCTAssertNil(record.takeNotInstalled(by: "1.0.0"))
        }
    }

    func testANewerDownloadTakesTheNoteAway() async throws {
        try await withRecord { defaults in
            for (kept, noted) in [("1.1.0", "1.1.0"), ("1.0.9", nil)] as [(String, String?)] {
                let record = UpdateRecord(defaults: defaults), source = ToldSource(.failed("made-up reason"))
                record.handOver(kept, from: "1.0.0")
                let updater = WindowsUpdater(manager: source, patience: .init(forRetry: .seconds(3_600)), record: record, log: { _ in })
                updater.start()
                XCTAssertEqual(updater.notInstalled, kept)
                await waitUntil { updater.automaticChecks == 1 }
                source.outcome = .downloaded("1.1.0")
                _ = await updater.check()
                XCTAssertEqual(updater.notInstalled, noted)
            }
        }
    }

    private final class SlowSource: AppUpdateSource, @unchecked Sendable {
        let currentVersion = "1.0.0"
        let told: [Int]
        let ends = DispatchSemaphore(value: 0)
        private(set) var checks = 0
        init(told: [Int]) { self.told = told }

        func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome {
            checks += 1
            for percent in told { telling(AppUpdateDownload(version: "1.1.0", percent: percent)) }
            ends.wait()
            return .downloaded("1.1.0")
        }

        func applyPendingAfterExit(_ restart: AppUpdateRestart) -> String? { nil }
    }

    private func waitUntil(_ isReached: () -> Bool) async {
        for _ in 0..<500 where !isReached() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func testADownloadTellsHowFarItIsUntilItEnds() async {
        let source = SlowSource(told: [0, 41, 42])
        let updater = WindowsUpdater(manager: source, log: { _ in })
        let check = Task { await updater.check() }
        await waitUntil { updater.download?.percent == 42 }
        XCTAssertEqual(updater.download?.words, L10n.format("Downloading %@…", "1.1.0") + " 42%")
        source.ends.signal()
        let outcome = await check.value
        XCTAssertEqual(outcome, .downloaded("1.1.0"))
        XCTAssertNil(updater.download)
        XCTAssertEqual(updater.line, .ready(build: "1.1.0"))
    }

    func testACheckWithoutAnAnswerEndsAndTheNextOneAsksAgain() async {
        let source = SlowSource(told: [])
        let updater = WindowsUpdater(manager: source, patience: .init(forAnswer: .seconds(2)), log: { _ in })
        let outcome = await updater.check()
        XCTAssertEqual(outcome, .failed(AppUpdateOutcome.noAnswer))
        XCTAssertEqual(AppUpdateOutcome.words(for: AppUpdateOutcome.noAnswer), L10n.string("The server took too long to answer."))
        XCTAssertNil(updater.line)
        let again = Task { await updater.check() }
        await waitUntil { source.checks == 2 }
        source.ends.signal()
        source.ends.signal()
        let second = await again.value
        XCTAssertEqual(second, .downloaded("1.1.0"))
        XCTAssertEqual(source.checks, 2)
    }

    func testADownloadThatEndsAfterItsCheckWasGivenUpIsOffered() async {
        let source = SlowSource(told: [])
        let updater = WindowsUpdater(manager: source, patience: .init(forAnswer: .milliseconds(100)), log: { _ in })
        let outcome = await updater.check()
        XCTAssertEqual(outcome, .failed(AppUpdateOutcome.noAnswer))
        XCTAssertNil(updater.line)
        source.ends.signal()
        await waitUntil { updater.line != nil }
        XCTAssertEqual(updater.line, .ready(build: "1.1.0"))
        XCTAssertEqual(source.checks, 1)
    }

    func testADownloadIsGivenUpOnlyWhenItStandsStill() async {
        let source = SlowSource(told: [12])
        let updater = WindowsUpdater(manager: source, patience: .init(forAnswer: .milliseconds(500), forProgress: .milliseconds(1_500)),
                                     log: { _ in })
        let start = ContinuousClock.now
        let outcome = await updater.check()
        XCTAssertEqual(outcome, .failed(AppUpdateOutcome.noAnswer))
        XCTAssertGreaterThan(ContinuousClock.now - start, .milliseconds(1_300))
        XCTAssertNil(updater.download)
        source.ends.signal()
    }

    func testTheAnswerOfACheckStaysForAMinuteAfterItWasSeen() {
        let start = ContinuousClock.now, upToDate = L10n.string("Up to date")
        var answer = UpdateCheckAnswer()
        XCTAssertNil(answer.shown(isSeen: true, at: start))
        answer.begin()
        XCTAssertTrue(answer.isChecking)
        answer.end(.none)
        XCTAssertFalse(answer.isChecking)
        XCTAssertEqual(answer.shown(isSeen: true, at: start), upToDate)
        XCTAssertEqual(answer.shown(isSeen: true, at: start + .seconds(59)), upToDate, "Looking again doesn't lengthen it")
        XCTAssertNil(answer.shown(isSeen: true, at: start + .seconds(60)))
        XCTAssertNil(answer.shown(isSeen: true, at: start + .seconds(61)))
    }

    func testAnAnswerThatCameWhileNobodyLookedWaitsForThePerson() {
        let start = ContinuousClock.now
        let failed = L10n.format("Couldn't check for updates: %@", AppUpdateOutcome.words(for: "made-up reason"))
        var answer = UpdateCheckAnswer()
        answer.begin()
        answer.end(.failed("made-up reason"))
        XCTAssertEqual(answer.shown(isSeen: false, at: start), failed, "The line is drawn as soon as the check ends")
        XCTAssertEqual(answer.shown(isSeen: false, at: start + .seconds(600)), failed, "An automatic check ended meanwhile")
        XCTAssertEqual(answer.shown(isSeen: true, at: start + .seconds(3_600)), failed, "The person comes back")
        XCTAssertEqual(answer.shown(isSeen: true, at: start + .seconds(3_630)), failed)
        XCTAssertNil(answer.shown(isSeen: true, at: start + .seconds(3_660)))
    }

    func testANewCheckOrADownloadLeavesNoOldAnswer() {
        let start = ContinuousClock.now
        var answer = UpdateCheckAnswer()
        answer.begin()
        answer.end(.none)
        XCTAssertNotNil(answer.shown(isSeen: true, at: start))
        answer.begin()
        XCTAssertNil(answer.shown(isSeen: true, at: start))
        answer.end(.none)
        XCTAssertNotNil(answer.shown(isSeen: true, at: start + .seconds(90)), "Its minute is its own")
        answer.begin()
        answer.end(.downloaded("1.1.0"))
        XCTAssertNil(answer.shown(isSeen: true, at: start + .seconds(91)))
    }

    func testOnlyAGitHubRepositoryIsReadThroughGitHub() {
        for feed in ["https://github.com/owner/app", "https://github.com/owner/app/"] {
            XCTAssertTrue(VelopackManager.isGitHubRepository(feed), feed)
        }
        for feed in ["http://github.com/owner/app", "https://github.com/owner", "https://github.com/owner/app/releases",
                     "https://github.com.example.test/owner/app", "https://example.test/owner/app", #"C:\updates\app"#, ""] {
            XCTAssertFalse(VelopackManager.isGitHubRepository(feed), feed)
        }
    }

    func testRestartsOnceNoTaskHasRunForAWhile() async {
        let updater = WindowsUpdater(manager: Source(), log: { _ in })
        _ = await updater.check()
        var tasks = 1
        var asked = 0
        var date = Date(timeIntervalSince1970: 0)
        func beAskedAgain() async {
            let before = asked
            for _ in 0..<6_000 where asked < before + 2 { try? await Task.sleep(for: .milliseconds(5)) }
            XCTAssertGreaterThanOrEqual(asked, before + 2)
        }
        func count() -> Int {
            asked += 1
            return tasks
        }
        let restarted = expectation(description: "restarted")
        updater.waitForTasks(activeTasks: count, now: { date }, interval: .milliseconds(5)) { restarted.fulfill() }
        XCTAssertEqual(updater.line, .waiting)

        await beAskedAgain()
        date += 60
        await beAskedAgain()
        tasks = 0
        await beAskedAgain()
        XCTAssertTrue(updater.isWaiting)
        date += YardletUpdateWaitPolicy.quietPeriod
        await fulfillment(of: [restarted], timeout: 30)
    }

    func testStoppingTheWaitOffersTheUpdateAgain() async {
        let updater = WindowsUpdater(manager: Source(), log: { _ in })
        _ = await updater.check()
        updater.waitForTasks(activeTasks: { 0 }, now: { Date(timeIntervalSince1970: 0) }, interval: .milliseconds(5)) {
            XCTFail("restarted after the wait was stopped")
        }
        updater.stopWaiting()
        XCTAssertEqual(updater.line, .ready(build: "1.1.0"))
        try? await Task.sleep(for: .milliseconds(40))
    }
}
