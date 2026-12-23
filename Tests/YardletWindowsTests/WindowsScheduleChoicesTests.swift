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
