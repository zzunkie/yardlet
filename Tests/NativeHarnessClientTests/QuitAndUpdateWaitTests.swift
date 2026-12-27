import AppKit
import Sparkle
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class QuitAndUpdateWaitTests: XCTestCase {

    func testTheQuitConfirmationSaysWhichTasksContinueWhenYardletOpensAgain() {
        let claude = session(.claudeCode, title: "Release notes")
        let cursor = session(.cursorAgent, title: "Lint pass")
        let codex = session(.codex, title: "Upload queue")
        func line(_ session: SessionRecord) -> String { "• \(session.title) (\(session.harness.displayName))" }

        let stops = QuitConfirmation(active: [claude, cursor], continuing: [])
        XCTAssertEqual(stops.title, L10n.string("Active tasks are still running"))
        XCTAssertEqual(stops.message, L10n.format("Quitting will stop these local tasks:\n%@",
                                                  [line(claude), line(cursor)].joined(separator: "\n")))
        XCTAssertEqual(stops.quitButton, L10n.string("Quit and stop active work"), "Unchanged with nothing to continue")

        let continues = QuitConfirmation(active: [claude, codex], continuing: [claude.id, codex.id])
        XCTAssertEqual(continues.message, L10n.format(
            "Quitting pauses these tasks. They continue where they left off when Yardlet opens again:\n%@",
            [line(claude), line(codex)].joined(separator: "\n")))
        XCTAssertEqual(continues.quitButton, L10n.string("Quit and continue later"))

        let mixed = QuitConfirmation(active: [claude, cursor, codex], continuing: [claude.id, codex.id])
        XCTAssertEqual(mixed.message,
            L10n.format("Quitting will stop these local tasks:\n%@", line(cursor)) + "\n\n"
            + L10n.format("These continue where they left off when Yardlet opens again:\n%@",
                          [line(claude), line(codex)].joined(separator: "\n")))
        XCTAssertEqual(mixed.quitButton, L10n.string("Quit and stop active work"))

        let alert = mixed.alert()
        XCTAssertEqual(alert.alertStyle, .warning)
        XCTAssertEqual(alert.buttons.map(\.title), [mixed.quitButton, L10n.string("Cancel")])

        for key in ["Quitting pauses these tasks. They continue where they left off when Yardlet opens again:\n%@",
                    "These continue where they left off when Yardlet opens again:\n%@", "Quit and continue later",
                    "Restart When Tasks Finish", "Waiting to Update", "Cancel Update",
                    "Tasks are still running. Yardlet can wait until they finish, then install and restart on its own.",
                    "Yardlet installs the update and restarts once no task is running."] {
            XCTAssertNotEqual(L10n.string(key, languageCode: "ko"), key, "Korean for \(key)")
            XCTAssertEqual(L10n.string(key, languageCode: "en"), key)
        }
        XCTAssertEqual(L10n.string("Waiting to Update", languageCode: "ko"), "업데이트 대기 중")
        XCTAssertEqual(L10n.string("Restart When Tasks Finish", languageCode: "ko"), "작업이 끝나면 다시 시작")
        XCTAssertTrue(L10n.string("These continue where they left off when Yardlet opens again:\n%@", languageCode: "ko")
            .contains("Yardlet을 다시 열면"))
    }

    func testTheAppModelNamesTheTasksItWouldContinueOnlyWithTheSettingOn() throws {
        let name = testDefaultsSuite("QuitAndUpdateWaitTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let claude = session(.claudeCode, title: "Release notes", providerSessionID: "claude-1")
        let codex = session(.codex, title: "Upload queue", providerSessionID: "codex-1")
        let cursor = session(.cursorAgent, title: "Lint pass", providerSessionID: "cursor-1")
        let sessions = [claude, codex, cursor]
        let model = AppModel(store: SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions)),
                             runtimeSelections: RuntimeSelectionStore(), preferences: defaults,
                             restoresIndexOnLaunch: false)
        XCTAssertEqual(model.tasksContinuingAfterRestart(), [claude.id, codex.id])
        let confirmation = QuitConfirmation(active: model.activeLocalSessions, continuing: model.tasksContinuingAfterRestart())
        XCTAssertTrue(confirmation.message.contains(L10n.format("These continue where they left off when Yardlet opens again:\n%@", "")
            .trimmingCharacters(in: .whitespacesAndNewlines)))

        defaults.set(false, forKey: RestartResumePreference.key)
        XCTAssertTrue(model.tasksContinuingAfterRestart().isEmpty)
        let off = QuitConfirmation(active: model.activeLocalSessions, continuing: model.tasksContinuingAfterRestart())
        XCTAssertEqual(off.quitButton, L10n.string("Quit and stop active work"))
        XCTAssertFalse(off.message.contains("\n\n"), "With the setting off the confirmation is as it was")
    }

    func testTheWaitInstallsOnlyAfterNoTaskHasRunForTheQuietPeriod() {
        let start = Date(timeIntervalSince1970: 1_000)
        typealias Policy = YardletUpdateWaitPolicy
        XCTAssertEqual(Policy.step(activeTasks: 2, quietSince: nil, now: start), .wait(quietSince: nil))
        XCTAssertEqual(Policy.step(activeTasks: 0, quietSince: nil, now: start), .wait(quietSince: start),
                       "The first quiet moment starts the count")
        XCTAssertEqual(Policy.step(activeTasks: 0, quietSince: start, now: start.addingTimeInterval(4)),
                       .wait(quietSince: start))
        XCTAssertEqual(Policy.step(activeTasks: 1, quietSince: start, now: start.addingTimeInterval(4)),
                       .wait(quietSince: nil), "A task that starts again resets it, as a queued follow-up would")
        XCTAssertEqual(Policy.step(activeTasks: 0, quietSince: start, now: start.addingTimeInterval(Policy.quietPeriod)),
                       .install)
        XCTAssertEqual(Policy.quietPeriod, 5)

        let chosen = candidate(digest: "a")
        XCTAssertTrue(Policy.isStillChosen(chosen, staged: candidate(digest: "a")))
        XCTAssertFalse(Policy.isStillChosen(chosen, staged: candidate(digest: "b")), "Another build staged meanwhile")
        XCTAssertFalse(Policy.isStillChosen(chosen, staged: nil), "Nothing staged any more, or already installed")
    }

    func testTheOfferPutsWaitingFirstOnlyWhileTasksRun() {
        XCTAssertEqual(YardletUpdateOffer.choices(hasRunningTasks: false), [.installNow, .cancel])
        XCTAssertEqual(YardletUpdateOffer.choices(hasRunningTasks: true), [.waitForTasks, .installNow, .cancel])
        XCTAssertEqual(YardletUpdateOffer.choice(for: .alertFirstButtonReturn, hasRunningTasks: true), .waitForTasks)
        XCTAssertEqual(YardletUpdateOffer.choice(for: .alertSecondButtonReturn, hasRunningTasks: true), .installNow)
        XCTAssertEqual(YardletUpdateOffer.choice(for: .alertThirdButtonReturn, hasRunningTasks: true), .cancel)
        XCTAssertEqual(YardletUpdateOffer.choice(for: .alertFirstButtonReturn, hasRunningTasks: false), .installNow)
        XCTAssertEqual(YardletUpdateOffer.choice(for: .alertSecondButtonReturn, hasRunningTasks: false), .cancel)
        XCTAssertEqual(YardletUpdateOffer.choice(for: .abort, hasRunningTasks: true), .cancel)

        let running = YardletUpdateOffer.alert(build: "abc1234", date: "Oct 16", hasRunningTasks: true)
        XCTAssertEqual(running.buttons.map(\.title), [L10n.string("Restart When Tasks Finish"),
                                                     L10n.string("Install and Restart"), L10n.string("Cancel")])
        XCTAssertTrue(running.informativeText.hasSuffix(L10n.string(
            "Tasks are still running. Yardlet can wait until they finish, then install and restart on its own.")))
        let idle = YardletUpdateOffer.alert(build: "abc1234", date: "Oct 16", hasRunningTasks: false)
        XCTAssertEqual(idle.buttons.map(\.title), [L10n.string("Install and Restart"), L10n.string("Cancel")])
        XCTAssertFalse(idle.informativeText.contains("\n\n"))
    }

    func testTheWaitWatchesTasksGoesOnWhenOneStartsAgainAndCanBeCancelled() async throws {
        let wait = YardletUpdateWait()
        let box = Box()
        box.active = 1
        box.outcomes = [.keepWaiting, .quitting]
        wait.start(.staged(candidate(digest: "a")), activeTasks: { box.active }, install: { chosen in
            box.installs.append(chosen)
            return box.outcomes.removeFirst()
        }, interval: .milliseconds(5), quietPeriod: 0.03)
        XCTAssertTrue(wait.isWaiting)
        XCTAssertEqual(YardletUpdateMenu.items(isWaiting: wait.isWaiting), [.waiting, .cancelWaiting])
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(box.installs.isEmpty, "Nothing while a task runs")

        box.active = 0
        try await waitUntil { box.installs.count == 2 }
        XCTAssertEqual(box.installs, [.staged(candidate(digest: "a")), .staged(candidate(digest: "a"))],
                       "A task that started at the last moment made it wait once more")
        XCTAssertTrue(wait.isWaiting, "Still shown as waiting while Yardlet quits")

        box.active = 1
        wait.keepWaiting()
        wait.cancel()
        XCTAssertFalse(wait.isWaiting)
        XCTAssertEqual(YardletUpdateMenu.items(isWaiting: wait.isWaiting), [.install])
        box.active = 0
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(box.installs.count, 2, "A cancelled wait installs nothing")
    }

    func testAnotherStagedBuildEndsTheWait() async throws {
        let wait = YardletUpdateWait()
        let box = Box()
        wait.start(.staged(candidate(digest: "a")), activeTasks: { 0 }, install: { chosen in
            box.installs.append(chosen)
            return .stop
        }, interval: .milliseconds(5), quietPeriod: 0)
        try await waitUntil { !wait.isWaiting }
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(box.installs, [.staged(candidate(digest: "a"))])
    }

    func testTheWaitedQuitRefusesWhileATaskRunsAndAPlainQuitStillAsks() async throws {
        let task = session(.claudeCode, title: "Release notes", providerSessionID: "claude-1")
        let model = AppModel(store: SessionStore(sessions: [task], repository: InMemorySessionRepository(sessions: [task])),
                             runtimeSelections: RuntimeSelectionStore(), restoresIndexOnLaunch: false)
        let delegate = NativeHarnessClientAppDelegate()
        delegate.model = model
        let box = Box()
        delegate.requestTermination = { box.terminationRequests += 1 }
        delegate.terminationPrompt = { _ in box.prompts += 1; return false }

        XCTAssertEqual(delegate.quitForWaitedUpdate(.staged(candidate(digest: "a"))), .keepWaiting)
        XCTAssertEqual(box.terminationRequests, 0, "No quit while the task runs")

        try await model.store.updateSession(id: task.id, status: .ready)
        let subagent = AgentRun(callerID: task.id, hostTaskID: task.id, harness: .codex, prompt: "Rate the app",
                                workspaceURL: task.workspaceURL, depth: 1)
        subagent.state = .running
        model.sessionTools.add(subagent)
        XCTAssertEqual(model.activeLocalSessions.map(\.id), [task.id])
        XCTAssertEqual(delegate.quitForWaitedUpdate(.staged(candidate(digest: "a"))), .keepWaiting)
        XCTAssertEqual(box.terminationRequests, 0, "No quit while its subagent works")

        subagent.state = .completed
        XCTAssertEqual(delegate.quitForWaitedUpdate(.staged(candidate(digest: "a"))), .quitting)
        XCTAssertEqual(box.terminationRequests, 1)

        try await model.store.updateSession(id: task.id, status: .running)
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(box.prompts, 0, "The wait never offers to stop a task")

        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(box.prompts, 1)

        delegate.quitComesFromUpdater = { box.quitFromUpdater }
        box.quitFromUpdater = true
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(box.prompts, 2, "Before Sparkle relaunches, a quit is the person's own")

        delegate.sparkleWillRelaunch()
        delegate.sparkleUpdatePrompt = { active in box.updatePrompts.append(active.map(\.id)); return box.updateChoice }
        box.updateChoice = .cancel
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(box.updatePrompts, [[task.id]], "Sparkle's quit asks what to do with the running task")
        XCTAssertEqual(box.prompts, 2)
        XCTAssertFalse(delegate.updateWait.isWaiting, "Cancel leaves no wait behind")

        box.updateChoice = .waitForTasks
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(box.updatePrompts.count, 2)
        XCTAssertEqual(delegate.updateWait.update, .sparkle)

        box.updateChoice = .cancel
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(delegate.updateWait.update, .sparkle, "Cancel keeps a wait chosen before")

        delegate.updateWait.cancel()
        box.quitFromUpdater = false
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(box.prompts, 3, "A plain quit still asks after Cancel Update")
        XCTAssertFalse(delegate.updateWait.isWaiting)
        box.quitFromUpdater = true
        box.updateChoice = .waitForTasks
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(box.updatePrompts.count, 4, "Install and Relaunch again, after Cancel Update, asks again")
        XCTAssertEqual(delegate.updateWait.update, .sparkle)
        XCTAssertEqual(delegate.quitForWaitedUpdate(.sparkle), .keepWaiting)
        try await model.store.updateSession(id: task.id, status: .ready)
        XCTAssertEqual(delegate.quitForWaitedUpdate(.sparkle), .quitting)
        XCTAssertEqual(box.terminationRequests, 2)

        try await model.store.updateSession(id: task.id, status: .running)
        box.quitFromUpdater = false
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(box.updatePrompts.count, 4, "A task that started just before the waited quit keeps the wait quiet")
        XCTAssertEqual(box.prompts, 3)
        XCTAssertEqual(delegate.updateWait.update, .sparkle)

        delegate.sparkleUpdateEnded()
        XCTAssertFalse(delegate.updateWait.isWaiting, "The update cycle ended, so nothing is left to wait for")
        await model.shutdown()
    }

    func testInstallNowFromSparkleStopsTheRunningTaskForTheUpdate() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("QuitAndUpdateWait.InstallNow")))
        let task = session(.claudeCode, title: "Release notes", providerSessionID: "claude-1")
        let model = AppModel(store: SessionStore(sessions: [task], repository: InMemorySessionRepository(sessions: [task])),
                             runtimeSelections: RuntimeSelectionStore(), preferences: defaults, restoresIndexOnLaunch: false)
        let delegate = NativeHarnessClientAppDelegate()
        delegate.model = model
        delegate.quitComesFromUpdater = { true }
        delegate.sparkleWillRelaunch()
        let box = Box()
        box.updateChoice = .waitForTasks
        delegate.sparkleUpdatePrompt = { active in
            box.updatePrompts.append(active.map(\.id))
            if box.updatePrompts.count == 2 {
                XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel,
                               "A second Install and Relaunch while the alert is open is turned away")
            }
            return box.updateChoice
        }
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(delegate.updateWait.update, .sparkle)

        box.updateChoice = .installNow
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater)
        XCTAssertEqual(box.updatePrompts.count, 2, "The quit that came in while asking opened no second alert")
        XCTAssertEqual(RestartResumeRecord.load(from: defaults)?.trigger, .update)
        XCTAssertFalse(delegate.updateWait.isWaiting, "Installing now ends the wait chosen before")
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateLater, "The shutdown is already under way")
        await model.shutdown()
    }

    func testTheSparkleOfferNamesTheVersionAndTheTasks() {
        let claude = session(.claudeCode, title: "Tidy the release notes")
        let cursor = session(.cursorAgent, title: "Clean up lint")
        let alert = YardletUpdateOffer.sparkleAlert(version: "0.12.3", active: [claude, cursor], continuing: [claude.id])
        XCTAssertEqual(alert.messageText, L10n.format("Install Yardlet %@?", "0.12.3"))
        XCTAssertEqual(alert.informativeText,
                       L10n.string("Tasks are still running. Yardlet can wait until they finish, then install and restart on its own.")
                       + "\n\n" + QuitConfirmation(active: [claude, cursor], continuing: [claude.id]).message)
        XCTAssertEqual(alert.buttons.map(\.title), [L10n.string("Restart When Tasks Finish"), L10n.string("Install and Restart"),
                                                    L10n.string("Cancel")])
        XCTAssertEqual(YardletUpdateOffer.sparkleAlert(version: nil, active: [claude], continuing: []).messageText,
                       L10n.string("Install the Yardlet update?"))
    }

    func testSparkleQuitsComeOnlyFromInsideTheAppBundle() {
        let app = URL(filePath: "/Applications/Yardlet.app")
        XCTAssertTrue(YardletSparkle.isInside(app, path:
            "/Applications/Yardlet.app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater"))
        XCTAssertFalse(YardletSparkle.isInside(app, path: "/Applications/Yardlet.app"))
        XCTAssertFalse(YardletSparkle.isInside(app, path: "/Applications/Yardlet.app.old/Contents/MacOS/Yardlet"))
        XCTAssertFalse(YardletSparkle.isInside(app, path: "/usr/bin/osascript"))
        XCTAssertFalse(YardletSparkle.quitComesFromUpdater(bundleURL: app), "No quit event is being handled")
    }

    func testAReadySparkleUpdateShowsTheStripAndTheWaitShowsWithoutAStagedBuild() {
        XCTAssertNil(MenuBarMenu.UpdateLine(ready: nil, sparkleVersion: nil, isWaiting: false))
        XCTAssertEqual(MenuBarMenu.UpdateLine(ready: nil, sparkleVersion: "0.12.3", isWaiting: false),
                       .ready(build: "0.12.3"))
        XCTAssertEqual(MenuBarMenu.UpdateLine(ready: nil, sparkleVersion: "0.12.3", isWaiting: true), .waiting)
        XCTAssertEqual(MenuBarMenu.UpdateLine(ready: nil, isWaiting: true), .waiting,
                       "Waiting on Sparkle's update shows even though no build is staged")
        XCTAssertEqual(MenuBarMenu.UpdateLine(ready: candidate(digest: "a"), sparkleVersion: "0.12.3", isWaiting: false),
                       .ready(build: "68650b4"))

        var menu = MenuBarMenu()
        menu.update = MenuBarMenu.UpdateLine(ready: nil, sparkleVersion: "0.12.3", isWaiting: false)
        let box = Box()
        var actions = MenuBarMenuController.Actions()
        actions.installUpdate = { box.installs.append(.sparkle) }
        let controller = MenuBarMenuController(content: { menu }, actions: actions)
        controller.menuNeedsUpdate(controller.menu)
        let item = controller.menu.items.first { $0.title == L10n.string("Restart to update") }
        XCTAssertEqual(item?.toolTip, L10n.string("Restart to update") + " · 0.12.3")
        XCTAssertEqual(item?.isEnabled, true)
        controller.chooseInstallUpdate(item ?? NSMenuItem())
        XCTAssertEqual(box.installs, [.sparkle], "The menu bar line opens Sparkle's own install")

        let context = SidebarAccountMenuContext(update: { menu.update }, onSelect: { box.chosen.append($0) })
        let strip = SidebarUpdateStrip(line: context.update() ?? .waiting) { context.onSelect(.installUpdate) }
        strip.onRestart()
        XCTAssertEqual(box.chosen, [.installUpdate], "The strip asks for the update the build installs with")
    }

    func testAReadySparkleUpdateLastsUntilItsCycleFails() throws {
        let sparkle = try XCTUnwrap(YardletSparkle(info: ["SUFeedURL": "https://example.com/appcast.xml",
                                                          "SUPublicEDKey": "key"]))
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                                 userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: nil)
        let item = try XCTUnwrap(SUAppcastItem(dictionary: [
            "title": "Yardlet 0.12.3", "sparkle:version": "123", "sparkle:shortVersionString": "0.12.3",
            "enclosure": ["url": "https://example.com/Yardlet.zip", "length": "1"],
        ]))
        var ended = 0
        sparkle.updateCycleEnded = { ended += 1 }

        XCTAssertFalse(sparkle.updater(updater, willInstallUpdateOnQuit: item, immediateInstallationBlock: {}))
        XCTAssertEqual(sparkle.readyVersion, "0.12.3")
        sparkle.updater(updater, didFinishUpdateCycleFor: .updatesInBackground, error: nil)
        XCTAssertEqual(sparkle.readyVersion, "0.12.3", "The update waits for the next quit")

        sparkle.updater(updater, willInstallUpdate: item)
        sparkle.updater(updater, didFinishUpdateCycleFor: .updates,
                        error: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.installationError.rawValue)))
        XCTAssertNil(sparkle.readyVersion, "A failed install leaves nothing to restart for")
        XCTAssertEqual(ended, 2)
    }

    func testCheckForUpdatesIsEnabledTheSameWayInBothMenus() throws {
        let sections = SettingsSection.available(hasAccounts: true, hasConnectors: false)
        for canCheck in [true, false] {
            let app = YardletUpdateMenu.items(isWaiting: false, checksForUpdates: true)
            XCTAssertEqual(app.map { $0.isEnabled(canCheckForUpdates: canCheck) }, [canCheck])
            let context = SidebarAccountMenuContext(settingsSections: sections, checksForUpdates: true,
                                                    canCheckForUpdates: { canCheck })
            let line = try XCTUnwrap(context.menu().sections.last?.items.first)
            XCTAssertEqual(line.destination, .checkForUpdates)
            XCTAssertEqual(line.isEnabled, canCheck, "The account menu never offers a check Sparkle would ignore")
        }
        XCTAssertEqual(YardletUpdateMenu.items(isWaiting: true).map { $0.isEnabled(canCheckForUpdates: false) },
                       [false, true], "Cancel Update stays available while Sparkle cannot check")
    }

    func testTheAccountMenuShowsTheWaitAndCancelsIt() throws {
        let sections = SettingsSection.available(hasAccounts: true, hasConnectors: false)
        let idle = SidebarAccountMenu.make(settingsSections: sections)
        XCTAssertEqual(idle.sections.last?.items.map(\.destination), [.installUpdate])
        XCTAssertEqual(SidebarAccountMenu.make(settingsSections: sections, checksForUpdates: true)
            .sections.last?.items.map(\.destination), [.checkForUpdates], "A build that updates with Sparkle")

        let waiting = SidebarAccountMenu.make(settingsSections: sections, updateIsWaiting: true)
        let lines = try XCTUnwrap(waiting.sections.last?.items)
        XCTAssertEqual(lines.map(\.destination), [.updateWaiting, .cancelUpdateWait])
        XCTAssertEqual(lines.map(\.title), [L10n.string("Waiting to Update"), L10n.string("Cancel Update")])
        XCTAssertEqual(lines.map(\.isEnabled), [false, true])
        XCTAssertEqual(lines.first?.help, L10n.string("Yardlet installs the update and restarts once no task is running."))
        XCTAssertEqual(Array(waiting.items.dropLast(2)), Array(idle.items.dropLast()), "Everything else is the same")

        let box = Box()
        let controller = SidebarAccountMenuController(content: waiting) { box.chosen.append($0) }
        let items = controller.menu.items.suffix(2)
        XCTAssertEqual(items.map(\.title), lines.map(\.title))
        XCTAssertEqual(items.map(\.isEnabled), [false, true])
        controller.choose(try XCTUnwrap(items.last))
        let deadline = Date().addingTimeInterval(testWaitLimitSeconds)
        while box.chosen.isEmpty, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(box.chosen, [.cancelUpdateWait])

        let context = SidebarAccountMenuContext(settingsSections: sections, updateIsWaiting: { true })
        XCTAssertEqual(context.menu().sections.last?.items.map(\.destination), [.updateWaiting, .cancelUpdateWait])
    }

    func testTheConfirmationsAndTheWaitingMenuRender() throws {
        let directory = try WindowlessRender.directory("followups-qa")
        let claude = session(.claudeCode, title: "Tidy the release notes")
        let codex = session(.codex, title: "Rewrite the upload queue")
        let cursor = session(.cursorAgent, title: "Clean up lint")
        let mixed = QuitConfirmation(active: [claude, cursor, codex], continuing: [claude.id, codex.id])
        let all = QuitConfirmation(active: [claude, codex], continuing: [claude.id, codex.id])
        let alerts: [(String, () -> NSAlert)] = [
            ("quit-confirmation", { mixed.alert() }),
            ("quit-continue", { all.alert() }),
            ("update-offer", { YardletUpdateOffer.alert(build: "68650b4", date: "Oct 16, 2026 at 9:40 PM",
                                                       hasRunningTasks: true) }),
            ("sparkle-update-offer", { YardletUpdateOffer.sparkleAlert(version: "0.12.3", active: [claude, cursor, codex],
                                                                      continuing: [claude.id, codex.id]) }),
        ]
        for (name, make) in alerts {
            for appearance in WindowlessRender.Appearance.allCases {
                let alert = make()
                alert.window.appearance = NSAppearance(named: appearance.appKitName)
                alert.layout()
                let frame = try XCTUnwrap(alert.window.contentView?.superview ?? alert.window.contentView)
                let bitmap = try WindowlessRender.capture(frame)
                XCTAssertTrue(WindowlessRender.drawsContent(bitmap, step: 6), name)
                try WindowlessRender.writePNG(bitmap, to: directory.appending(path: "\(name)-\(appearance.suffix).png"))
            }
        }

        let account = SidebarAccountMenu.make(settingsSections:
            SettingsSection.available(hasAccounts: true, hasConnectors: true), updateIsWaiting: true)
        let appMenu = YardletUpdateMenu.items(isWaiting: true)
        try WindowlessRender.hostedInBothAppearances("update-menu", in: directory, size: NSSize(width: 640, height: 250)) { appearance in
            WaitingMenus(appMenu: appMenu, account: account)
                .environment(\.colorScheme, appearance.colorScheme)
        }

        let downloading = SidebarAccountMenu.make(settingsSections:
            SettingsSection.available(hasAccounts: true, hasConnectors: true), checksForUpdates: true,
            canCheckForUpdates: false)
        try WindowlessRender.hostedInBothAppearances("sparkle-update", in: directory, size: NSSize(width: 640, height: 290)) { appearance in
            VStack(alignment: .leading, spacing: 0) {
                WaitingMenus(appMenu: YardletUpdateMenu.items(isWaiting: false, checksForUpdates: true),
                             account: downloading, canCheckForUpdates: false)
                SidebarUpdateStripLabel(line: .ready(build: "0.12.3"))
                    .frame(width: 260)
                    .padding(.horizontal, 28)
            }
            .frame(width: 640, height: 290, alignment: .topLeading)
            .background(appearance.colorScheme == .dark ? Color(white: 0.11) : Color(white: 0.86))
            .environment(\.colorScheme, appearance.colorScheme)
        }
    }

    private func session(_ harness: HarnessKind, title: String, providerSessionID: String? = nil) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: URL(filePath: "/tmp/quit-update"),
                      runtimeExecutableURL: URL(filePath: "/tmp/agent"), title: title, status: .running,
                      providerSessionID: providerSessionID)
    }

    private func candidate(digest: String) -> YardletUpdater.Candidate {
        YardletUpdater.Candidate(bundleURL: URL(filePath: "/tmp/Pending/Yardlet.app"), commit: "68650b4",
                                 hasUncommittedChanges: false, builtAt: nil, executableDigest: digest)
    }

    private final class Box {
        var active = 0
        var installs: [YardletUpdateWait.Update] = []
        var outcomes: [YardletUpdateWait.Outcome] = []
        var terminationRequests = 0
        var prompts = 0
        var chosen: [SidebarAccountMenu.Destination] = []
        var quitFromUpdater = false
        var updatePrompts: [[UUID]] = []
        var updateChoice: YardletUpdateOffer = .cancel
    }
}

private struct WaitingMenus: View {
    let appMenu: [YardletUpdateMenu]
    let account: SidebarAccountMenu
    var canCheckForUpdates = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            panel(header: "Yardlet", lines: appMenu.map { Line(title: $0.title, symbol: nil, enabled: $0.isEnabled(canCheckForUpdates: canCheckForUpdates)) }
                  + [Line(title: L10n.string("Settings…"), symbol: nil, enabled: true)])
            panel(header: L10n.string("Settings"), lines: account.sections.suffix(3).flatMap { section in
                section.items.map { Line(title: $0.title, symbol: $0.systemName, enabled: $0.isEnabled) }
            })
        }
        .padding(28)
        .frame(width: 640, height: 250, alignment: .topLeading)
        .background(colorScheme == .dark ? Color(white: 0.11) : Color(white: 0.86))
    }

    private struct Line: Hashable {
        let title: String
        let symbol: String?
        let enabled: Bool
    }

    private func panel(header: String, lines: [Line]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(header).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 12).frame(height: 22)
            ForEach(lines, id: \.self) { line in
                HStack(spacing: 7) {
                    if let symbol = line.symbol {
                        Image(systemName: symbol).frame(width: 16)
                    }
                    Text(line.title)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 13))
                .foregroundStyle(line.enabled ? Color.primary : Color.secondary.opacity(0.7))
                .padding(.horizontal, 12)
                .frame(height: 22)
            }
        }
        .padding(.vertical, 5)
        .frame(width: 270, alignment: .leading)
        .background(colorScheme == .dark ? Color(white: 0.17) : Color(white: 0.965),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.5 : 0.18), radius: 12, y: 6)
    }
}
