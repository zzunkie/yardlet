import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsUpdateWaitTests: XCTestCase {
    private final class Source: AppUpdateSource, @unchecked Sendable {
        let currentVersion = "1.0.0"
        let pendingVersion: String? = nil
        private(set) var applied: [AppUpdateRestart] = []
        func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome {
            .downloaded("1.1.0")
        }
        func applyPendingAfterExit(_ restart: AppUpdateRestart, confirmedVersion: String?) -> AppUpdateHandOver {
            applied.append(restart)
            return .handedOver("1.1.0")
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

    private func plan(_ restart: AppUpdateRestart, confirmed: String? = nil, reopens: Bool = false) -> AppQuitPlan {
        AppQuitPlan(reopens: reopens, restart: restart, confirmedVersion: confirmed, hasUpdater: true)
    }

    func testADownloadedUpdateIsOfferedAndInstallsOnceWhenYardletEnds() async {
        let source = Source()
        let updater = WindowsUpdater(manager: source, log: { _ in })
        XCTAssertNil(updater.line)

        let outcome = await updater.check()
        XCTAssertEqual(outcome, .downloaded("1.1.0"))
        XCTAssertEqual(updater.line, .ready(build: "1.1.0"))

        updater.prepareToLeave(plan(.whileWatched))
        updater.applyOnExit()
        updater.applyOnExit()
        XCTAssertEqual(source.applied, [.whileWatched])
        XCTAssertFalse(updater.leavesRestart)
    }

    func testARestartIsLeftToYardletWhenTheUpdateCannotBeHandedOver() {
        for (restart, isLeft) in [(AppUpdateRestart.none, false), (.whileWatched, true), (.unattended, true)] {
            let updater = WindowsUpdater(manager: SlowSource(told: []), log: { _ in })
            updater.prepareToLeave(plan(restart))
            updater.applyOnExit()
            XCTAssertEqual(updater.leavesRestart, isLeft)
        }
    }

    private final class ToldSource: AppUpdateSource, @unchecked Sendable {
        private(set) var checks = 0
        let currentVersion: String
        let pendingVersion: String? = nil
        var outcome: AppUpdateOutcome
        init(_ outcome: AppUpdateOutcome, currentVersion: String = "1.0.0") {
            (self.outcome, self.currentVersion) = (outcome, currentVersion)
        }
        func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome {
            checks += 1
            return outcome
        }
        func applyPendingAfterExit(_ restart: AppUpdateRestart, confirmedVersion: String?) -> AppUpdateHandOver { .handedOver("1.1.0") }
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
        let pendingVersion: String? = nil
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

        func applyPendingAfterExit(_ restart: AppUpdateRestart, confirmedVersion: String?) -> AppUpdateHandOver { .nothing }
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

    private final class KeptSource: AppUpdateSource, @unchecked Sendable {
        let currentVersion = "0.12.0"
        let pendingVersion: String?
        let found: String?
        private(set) var checks = 0
        private(set) var applied: [String] = []
        private(set) var restarts: [AppUpdateRestart] = []
        init(_ pending: String?, found: String? = nil) { (pendingVersion, self.found) = (pending, found ?? pending) }
        func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome {
            checks += 1
            return found.map { .downloaded($0) } ?? AppUpdateOutcome.none
        }
        func applyPendingAfterExit(_ restart: AppUpdateRestart, confirmedVersion: String?) -> AppUpdateHandOver {
            restarts.append(restart)
            return AppUpdateHandOver.of(waiting: { pendingVersion }, version: { $0 }, over: currentVersion,
                                        confirmed: confirmedVersion) {
                applied.append($0)
                return true
            }
        }
    }

    private func quit(_ waiting: String, offering found: String?, restart: AppUpdateRestart, confirmed: String?, installs: Bool,
                      line: UInt = #line) async throws {
        try await withRecord { defaults in
            let source = KeptSource(waiting, found: found), record = UpdateRecord(defaults: defaults)
            var lines: [String] = []
            let updater = WindowsUpdater(manager: source, record: record, log: { lines.append($0) })
            if found != nil { _ = await updater.check() }
            XCTAssertEqual(updater.downloaded, found, line: line)
            updater.prepareToLeave(plan(restart, confirmed: confirmed))
            XCTAssertEqual(updater.willApplyOnExit, installs, line: line)
            updater.applyOnExit()
            XCTAssertEqual(source.applied, installs ? [waiting] : [], line: line)
            XCTAssertEqual(lines.contains("update: \(waiting) is left until the person chooses it"), !installs, line: line)
            XCTAssertEqual(updater.leavesRestart, !installs && restart != .none, "Yardlet opens again as it is", line: line)
            XCTAssertEqual(record.takeNotInstalled(by: "0.12.0"), installs ? waiting : nil, line: line)
        }
    }

    func testAnotherMajorVersionIsInstalledOnlyWhenThePersonChoseIt() async throws {
        let restarts: [AppUpdateRestart] = [.none, .whileWatched, .unattended]
        for version in ["1.0.0", "1.0.0-beta.1", "?"] {
            for restart in restarts {
                try await quit(version, offering: version, restart: restart, confirmed: nil, installs: false)
                try await quit(version, offering: nil, restart: restart, confirmed: nil, installs: false)
            }
        }
        for restart in restarts.dropFirst() {
            try await quit("1.0.0", offering: "1.0.0", restart: restart, confirmed: "1.0.0", installs: true)
        }
        for restart in restarts {
            try await quit("0.12.1", offering: "0.12.1", restart: restart, confirmed: nil, installs: true)
            try await quit("0.12.1", offering: nil, restart: restart, confirmed: nil, installs: true)
        }
    }

    func testAPackageOfAVersionThatWasNotOfferedIsNotInstalled() async throws {
        try await quit("1.0.0", offering: "0.12.1", restart: .none, confirmed: nil, installs: false)
        try await quit("1.0.0", offering: "0.12.1", restart: .whileWatched, confirmed: nil, installs: false)
        try await quit("1.0.0", offering: "0.12.1", restart: .unattended, confirmed: "0.12.1", installs: false)
        try await quit("2.0.0", offering: "1.0.0", restart: .whileWatched, confirmed: "1.0.0", installs: false)
    }

    func testRelaunchOpensYardletOnceWhateverTheAppRemembers() async throws {
        let cases: [(waiting: String?, found: String?, installs: Bool)] = [
            ("0.12.1", "1.0.0", true), ("0.12.1", nil, true), ("0.12.1", "0.12.1", true), ("1.0.0", "0.12.1", false),
            ("1.0.0", nil, false), ("1.0.0", "1.0.0", false), (nil, "1.0.0", false), (nil, nil, false)
        ]
        for (waiting, found, installs) in cases {
            let name = "\(waiting ?? "nothing") waiting, \(found ?? "nothing") remembered"
            try await withRecord { defaults in
                let source = KeptSource(waiting, found: found)
                let updater = WindowsUpdater(manager: source, record: UpdateRecord(defaults: defaults), log: { _ in })
                if found != nil { _ = await updater.check() }
                XCTAssertEqual(updater.downloaded, found, name)
                let leaving = plan(.none, reopens: true)
                updater.prepareToLeave(leaving)
                updater.applyOnExit()
                XCTAssertEqual(source.applied, installs ? ["0.12.1"] : [], name)
                XCTAssertEqual(source.restarts, [.whileWatched], name)
                XCTAssertFalse(leaving.reopens, name)
                XCTAssertEqual(updater.leavesRestart, !installs, name)
            }
        }
    }

    func testRelaunchOpensYardletItselfInACopyThatDoesNotUpdate() {
        XCTAssertTrue(AppQuitPlan(reopens: true, restart: .none, confirmedVersion: nil, hasUpdater: false).reopens)
        XCTAssertFalse(AppQuitPlan(reopens: false, restart: .none, confirmedVersion: nil, hasUpdater: false).reopens)
    }

    func testAnUpdateThatWaitedForTasksKeepsItsAnswerWhenRelaunchIsBeingAsked() async throws {
        try await withRecord { defaults in
            let source = KeptSource("1.0.0")
            let updater = WindowsUpdater(manager: source, record: UpdateRecord(defaults: defaults), log: { _ in })
            let leaving = plan(.unattended, confirmed: "1.0.0", reopens: true)
            XCTAssertEqual(leaving.restart, .unattended)
            XCTAssertEqual(leaving.confirmedVersion, "1.0.0")
            XCTAssertFalse(leaving.reopens)
            updater.prepareToLeave(leaving)
            updater.applyOnExit()
            XCTAssertEqual(source.applied, ["1.0.0"])
            XCTAssertEqual(source.restarts, [.unattended])
            XCTAssertFalse(updater.leavesRestart)
        }
    }

    private final class LateSource: AppUpdateSource, @unchecked Sendable {
        let currentVersion = "0.12.0"
        let pendingVersion: String? = "1.0.0"
        let answer = DispatchSemaphore(value: 0)
        private(set) var checks = 0
        private(set) var applied: [String] = []
        func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome {
            checks += 1
            answer.wait()
            return .downloaded("0.12.1")
        }
        func applyPendingAfterExit(_ restart: AppUpdateRestart, confirmedVersion: String?) -> AppUpdateHandOver {
            AppUpdateHandOver.of(waiting: { pendingVersion }, version: { $0 }, over: currentVersion, confirmed: confirmedVersion) {
                applied.append($0)
                return true
            }
        }
    }

    func testAnOfferKeepsItsVersionAndItsQuestionWhenAnotherVersionArrives() async throws {
        try await withRecord { defaults in
            let source = LateSource()
            let updater = WindowsUpdater(manager: source, record: UpdateRecord(defaults: defaults), log: { _ in })
            let check = Task { await updater.check() }
            await waitUntil { source.checks == 1 }
            updater.start()
            await waitUntil { updater.offer != nil }
            let offer = try XCTUnwrap(updater.offer)
            source.answer.signal()
            _ = await check.value
            XCTAssertEqual(updater.offer, AppUpdateOffer(version: "0.12.1", over: "0.12.0"))
            XCTAssertEqual(offer, AppUpdateOffer(version: "1.0.0", over: "0.12.0"))
            XCTAssertTrue(offer.requiresConfirmation)
            XCTAssertEqual(AppUpdateDecision.of(offer, answer: nil), .keepOpen, "1.0.0 is not installed without an answer")
            XCTAssertEqual(AppUpdateDecision.of(offer, answer: .cancel), .keepOpen)
            XCTAssertEqual(AppUpdateDecision.of(offer, answer: .installNow), .leave(confirmedVersion: "1.0.0"))
            XCTAssertEqual(AppUpdateDecision.of(offer, answer: .waitForTasks), .waitForTasks(confirmedVersion: "1.0.0"))

            let later = try XCTUnwrap(updater.offer)
            for answer in [nil, .installNow] as [YardletUpdateOffer?] {
                XCTAssertEqual(AppUpdateDecision.of(later, answer: answer), .leave(confirmedVersion: nil))
            }
            updater.prepareToLeave(plan(.whileWatched, confirmed: later.confirmedVersion))
            updater.applyOnExit()
            XCTAssertEqual(source.applied, [], "An offer that asked nothing confirms nothing")
            XCTAssertTrue(updater.leavesRestart)
        }
    }

    func testTheWaitingPackageIsLookedForOnceAndThatOneIsHandedOver() {
        final class Package {
            let version: String
            init(_ version: String) { self.version = version }
        }
        func start(_ packages: [Package], accepts: Bool = true) -> (handOver: AppUpdateHandOver, looked: Int, applied: [Package]) {
            var looked = 0, applied: [Package] = []
            let handOver = AppUpdateHandOver.of(waiting: { () -> Package? in
                defer { looked += 1 }
                return packages.indices.contains(looked) ? packages[looked] : nil
            }, version: { $0.version }, over: "0.12.0", confirmed: nil) {
                applied.append($0)
                return accepts
            }
            return (handOver, looked, applied)
        }
        let same = Package("0.12.1"), major = Package("1.0.0")
        let first = start([same, major])
        XCTAssertEqual(first.handOver, .handedOver("0.12.1"))
        XCTAssertEqual(first.looked, 1)
        XCTAssertTrue(first.applied.count == 1 && first.applied[0] === same)
        let left = start([major, same])
        XCTAssertEqual(left.handOver, .left("1.0.0"))
        XCTAssertEqual(left.looked, 1)
        XCTAssertTrue(left.applied.isEmpty)
        XCTAssertEqual(start([same], accepts: false).handOver, .failed("0.12.1"))
        XCTAssertEqual(start([]).handOver, .nothing)
    }

    func testACopyTheUpdaterOpenedDoesNotStartTheUpdaterAgain() {
        XCTAssertTrue(VelopackStart.openedByUpdater(["VELOPACK_RESTART": "true"]))
        XCTAssertFalse(VelopackStart.openedByUpdater([:]))
    }

    func testTheArgumentsOfAStartReachTheUpdater() {
        let starts: [[String]] = [[], ["yardlet-remote://pair?code=1"], ["--flag", "한글 경로", ""]]
        for texts in starts {
            let read = VelopackManager.withCStrings(texts) { words, count in
                (0..<count).map { index in words?[index].map { String(cString: $0) } ?? "missing" }
            }
            XCTAssertEqual(read, texts)
        }
    }

    func testAnUpdateDownloadedEarlierIsOfferedAgainWithoutACheck() async throws {
        try await withRecord { defaults in
            let source = KeptSource("1.0.0")
            let updater = WindowsUpdater(manager: source, record: UpdateRecord(defaults: defaults), log: { _ in })
            updater.start()
            await waitUntil { updater.line != nil }
            XCTAssertEqual(updater.line, .ready(build: "1.0.0", requiresConfirmation: true))
            XCTAssertEqual(updater.line?.title, L10n.format("Update to %@", "1.0"))
            XCTAssertEqual(GeneralSettings.updateText(updater),
                           L10n.format("Version %@ is ready. Yardlet won't install it until you choose to update.", "1.0.0"))
            try? await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(source.checks, 0)
            updater.applyOnExit()
            XCTAssertEqual(source.applied, [])
        }
    }

    func testAnUpdateThatCouldNotBePutInPlaceIsStillLookedFor() async throws {
        try await withRecord { defaults in
            let source = KeptSource("0.12.1"), record = UpdateRecord(defaults: defaults)
            record.handOver("0.12.1", from: "0.12.0")
            let updater = WindowsUpdater(manager: source, record: record, log: { _ in })
            updater.start()
            await waitUntil { updater.downloaded != nil }
            XCTAssertEqual(source.checks, 1, "A newer version can take its place")
            XCTAssertEqual(updater.notInstalled, "0.12.1")
        }
    }

    func testSettingsSaysThatTheSameMajorVersionInstallsOnQuitting() async {
        let updater = WindowsUpdater(manager: KeptSource("0.12.1"), log: { _ in })
        _ = await updater.check()
        XCTAssertEqual(GeneralSettings.updateText(updater),
                       L10n.format("Version %@ is ready and installs when Yardlet quits.", "0.12.1"))
    }
}
