import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsScheduleChoicesTests: XCTestCase {
    func testTheChoicesReadTheFolderOfTheDraftsPlace() throws {
        let root = URL(filePath: "C:/work/app", directoryHint: .isDirectory)
        let project = Project(name: "App", primaryRoot: root)
        var draft = ScheduleDraft(now: Date(timeIntervalSince1970: 0), place: .project(project.id), harness: .codex,
                                  accountID: "second")
        var picks = ScheduleRunChoices.Picks(draft, projects: [project])
        XCTAssertEqual(picks.folder, project.primaryRoot)
        XCTAssertEqual(picks.accountID, "second")
        draft.place = .folder("C:/other")
        picks = ScheduleRunChoices.Picks(draft, projects: [project])
        XCTAssertEqual(picks.folder?.lastPathComponent, "other")
        draft.place = .chat
        XCTAssertNil(ScheduleRunChoices.Picks(draft, projects: [project]).folder)
    }

    func testAHiddenProjectOfAScheduleIsOfferedAndSavingKeepsIt() {
        let root = URL(filePath: "C:/work/app", directoryHint: .isDirectory)
        var hidden = Project(name: "App", primaryRoot: root)
        hidden.isHidden = true
        var other = Project(name: "Other", primaryRoot: URL(filePath: "C:/work/other", directoryHint: .isDirectory))
        other.isHidden = true
        let now = Date(timeIntervalSince1970: 0)
        let existing = ScheduledTask(name: "Daily", prompt: "Go.", trigger: .daily(ScheduleTime(hour: 9, minute: 0)),
                                     destination: ScheduleDestination(harness: .codex, workspacePath: "C:/work/app",
                                                                      projectID: hidden.id, startsInNewWorktree: true))
        XCTAssertEqual(ScheduleDraft.projects([hidden, other], for: existing).map(\.id), [hidden.id])
        XCTAssertEqual(ScheduleDraft.projects([hidden, other], for: nil).map(\.id), [])
        let draft = ScheduleDraft(editing: existing, now: now)
        for projects in [[hidden], []] {
            XCTAssertEqual(draft.schedule(projects: projects, existing: existing, now: now), existing)
        }
        var deeper = existing
        deeper.destination.workspacePath = "C:/work/app/web"
        XCTAssertEqual(ScheduleDraft(editing: deeper, now: now).schedule(projects: [hidden], existing: deeper, now: now), deeper)
        var moved = existing
        moved.destination.workspacePath = "C:/old/app"
        XCTAssertEqual(ScheduleDraft(editing: moved, now: now).schedule(projects: [hidden], existing: moved, now: now)
            .destination.workspacePath, ProjectSidebarPresentation.normalizedPath(for: root))
    }

    func testAnAccountThatIsGoneIsNamedAsThat() {
        let store = ProviderConnectionStore()
        let options = store.scheduleAccounts(for: .codex, saved: "gone")
        XCTAssertEqual(options.first, ScheduleAccountOption(id: "gone", title: L10n.string("Account unavailable")))
        XCTAssertEqual(Array(options.dropFirst()), store.scheduleAccounts(for: .codex, saved: nil))
    }

    func testAProfileThatIsGoneShowsAsShared() {
        let id = UUID()
        let options = ScheduleRunChoices.profiles([(id: id, name: "Work")])
        XCTAssertEqual(options.count, 3)
        XCTAssertEqual(ScheduleRunChoices.shownProfile(id.uuidString, among: options)?.title, "Work")
        XCTAssertEqual(ScheduleRunChoices.shownProfile("temporary", among: options), options.last)
        XCTAssertEqual(ScheduleRunChoices.shownProfile(UUID().uuidString, among: options), options.first)
        XCTAssertEqual(ScheduleRunChoices.shownProfile(nil, among: options), options.first)
    }
}
