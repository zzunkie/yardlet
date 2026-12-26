import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsProjectSaveTests: XCTestCase {
    func testOnlyAChangeThatWaitsIsSavedWhenQuitting() {
        let repository = InMemoryProjectRepository()
        let store = ProjectStore(repository: repository)
        store.persistChanges()
        XCTAssertNil(repository.snapshot)
        let project = store.ensureProject(forRoot: URL(filePath: "C:/work/first", directoryHint: .isDirectory))
        store.rename(project.id, to: "Renamed")
        store.persistChanges()
        XCTAssertEqual(repository.snapshot?.projects.map(\.name), ["Renamed"])
        repository.snapshot = nil
        store.persistChanges()
        XCTAssertNil(repository.snapshot)
    }

    func testAFolderIsTheMainFolderOfOneProjectOnly() {
        let repository = InMemoryProjectRepository()
        let store = ProjectStore(repository: repository)
        let first = URL(filePath: "C:/work/first", directoryHint: .isDirectory)
        let second = URL(filePath: "C:/work/second", directoryHint: .isDirectory)
        let one = store.ensureProject(forRoot: first), two = store.ensureProject(forRoot: second)
        XCTAssertTrue(store.addRoot(second, to: one.id))
        XCTAssertFalse(store.setPrimaryRoot(URL(filePath: "c:/WORK/second", directoryHint: .isDirectory), for: one.id))
        XCTAssertTrue(store.canMakePrimary(first, of: one.id))
        repository.save(ProjectSnapshot(projects: [Project(name: "One", primaryRoot: two.primaryRoot), two]))
        let saved = ProjectStore(repository: repository)
        XCTAssertEqual(saved.projectNames(for: saved.visibleGroups(sessions: [])).count, 1)
    }
}
