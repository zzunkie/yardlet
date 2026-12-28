import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsHostFileOpeningTests: XCTestCase {
    @MainActor
    private final class Desk {
        var opened: [String] = []
        var shown: [String] = []
        var told: [String?] = []
        var asked: [HostFileOpening.File] = []
        var refuses = false
        var waiting: [CheckedContinuation<Result<URL, RemoteHostFiles.Failure>, Never>] = []

        var doors: HostFileOpening.Doors {
            .init(runs: WindowsFileExplorer.runs, open: { copy, refused in
                self.opened.append(copy.lastPathComponent)
                if self.refuses { refused() }
            }, reveal: { self.shown.append($0.lastPathComponent) })
        }

        lazy var opening = HostFileOpening { file in
            self.asked.append(file)
            return await withCheckedContinuation { self.waiting.append($0) }
        }

        func press(_ path: String, _ place: HostFileOpening.Place) {
            opening.open(.init(taskID: "task", path: path), in: place, doors: doors, host: "Studio") { self.told.append($0) }
        }

        func answer(_ result: Result<URL, RemoteHostFiles.Failure>) async throws {
            try await wait { !self.waiting.isEmpty }
            let left = opening.fetching.count - 1
            waiting.removeFirst().resume(returning: result)
            try await wait { self.opening.fetching.count == left }
        }

        private func wait(until fits: () -> Bool) async throws {
            for _ in 0..<500 where !fits() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(fits())
        }
    }

    private func copy(_ name: String) -> Result<URL, RemoteHostFiles.Failure> {
        .success(HostFileOpening.expectedCopy(of: name))
    }

    func testADocumentOpensInItsAppOnceItIsFetched() async throws {
        let desk = Desk()
        desk.press("docs/report.docx", .itsApp)
        XCTAssertEqual(desk.opening.fetching, [.init(taskID: "task", path: "docs/report.docx")])
        XCTAssertEqual(desk.opened, [])
        try await desk.answer(copy("report.docx"))
        XCTAssertEqual(desk.asked, [.init(taskID: "task", path: "docs/report.docx")])
        XCTAssertEqual(desk.opened, ["report.docx"])
        XCTAssertEqual(desk.shown, [])
        XCTAssertEqual(desk.told, [nil])
    }

    func testAProgramIsOnlyShownInFileExplorer() async throws {
        let desk = Desk()
        for name in ["setup.exe", "run.bat", "tool.ps1", "macro.js", "link.lnk"] {
            desk.press(name, .itsApp)
            try await desk.answer(copy(name))
            XCTAssertEqual(desk.shown.last, name)
        }
        desk.press("notes.txt", .itsApp)
        try await desk.answer(copy("notes.exe"))
        XCTAssertEqual(desk.shown.last, "notes.exe", "the name the host answers with counts")
        XCTAssertEqual(desk.opened, [])
    }

    func testShowingACopyOpensNothing() async throws {
        let desk = Desk()
        desk.press("report.docx", .folder)
        try await desk.answer(copy("report.docx"))
        XCTAssertEqual(desk.shown, ["report.docx"])
        XCTAssertEqual(desk.opened, [])
    }

    func testASecondPressWhileFetchingDoesNothing() async throws {
        let desk = Desk()
        desk.press("a.docx", .itsApp)
        desk.press("a.docx", .itsApp)
        desk.press("a.docx", .folder)
        desk.press("b.docx", .itsApp)
        XCTAssertEqual(desk.told.count, 2)
        try await desk.answer(copy("a.docx"))
        try await desk.answer(copy("b.docx"))
        XCTAssertEqual(desk.asked.map(\.path), ["a.docx", "b.docx"])
        XCTAssertEqual(desk.opened, ["a.docx", "b.docx"])
        desk.press("a.docx", .itsApp)
        try await desk.answer(copy("a.docx"))
        XCTAssertEqual(desk.opened, ["a.docx", "b.docx", "a.docx"])
    }

    func testAFailureIsToldInTheHostsWords() async throws {
        let desk = Desk()
        for failure in [RemoteHostFiles.Failure.notServed, .tooLarge, .unavailable(nil)] {
            desk.press("a.docx", .itsApp)
            try await desk.answer(.failure(failure))
            XCTAssertEqual(desk.told.last, failure.message(host: "Studio"))
        }
        desk.refuses = true
        desk.press("a.docx", .itsApp)
        try await desk.answer(copy("a.docx"))
        XCTAssertEqual(desk.told.last, L10n.format("%@ could not be opened in its app.", "a.docx"))
        XCTAssertEqual(desk.opened, ["a.docx"])
        XCTAssertEqual(desk.shown, [])
    }

    func testOnlyWhatIsNoProgramOffersItsApp() {
        func places(_ path: String) -> [HostFileOpening.Place] { HostFileOpening.places(of: path, runs: WindowsFileExplorer.runs) }
        for path in ["docs/report.docx", "book.xlsx", "all.zip", "/Users/dana/app/notes.md", #"C:\work\report.docx"#] {
            XCTAssertEqual(places(path), [.itsApp, .folder], path)
        }
        for path in ["setup.exe", "setup.exe.", "bin/run.cmd", #"C:\work\setup.msi"#] {
            XCTAssertEqual(places(path), [.folder], path)
        }
        for path in ["", "manual/", #"C:\work\"#] { XCTAssertEqual(places(path), [], path) }
    }
}
