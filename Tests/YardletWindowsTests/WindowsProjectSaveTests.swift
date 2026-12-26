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
}
