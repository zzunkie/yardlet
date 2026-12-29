import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class NotesDesignRenderingTests: XCTestCase {
    static let sample = """
        Why sign-in was slow

        Every launch took more than two seconds to sign in.

        ## It read expired sessions too

        So now we changed it so that expired sessions are not read at all.

        - [ ] Measure the launch again
        - [x] Skip expired sessions

        ```
        sessions.filter { !$0.isExpired }
        ```
        """

    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    func testANoteOpensInTheNotesTabWithItsToolsAndTakesARevision() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
        let size = NSSize(width: 1280, height: 800)
        for appearance in WindowlessRender.Appearance.allCases {
            let (model, defaults) = try Self.makeModel(in: self)
            let book = try Self.makeBook(defaults: defaults, notes: ["Why sign-in was slow.md": Self.sample], in: self)
            let host = Self.makeHost(model, book: book, defaults: defaults, appearance: appearance, size: size)
            defer { host.close() }
            host.settle(passes: 10)
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Notes")))
            await host.settle(until: { !host.frames(labelled: "Why sign-in was slow").isEmpty })
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: "Why sign-in was slow"))
            await host.settle(until: { !host.frames(labelled: L10n.string("Ask about this note")).isEmpty })
            host.settle(passes: 6)
            let labels = Set(host.accessibilityElements().map(\.label))
            for label in [L10n.string("Format"), L10n.string("Insert image…"), L10n.string("Share"), L10n.string("Note text"),
                          L10n.string("New note")] {
                XCTAssertTrue(labels.contains(label), "\(label) in \(appearance.suffix)")
            }
            let field = try XCTUnwrap(host.frames(labelled: L10n.string("Ask about this note")).first)
            let ratio = WindowlessRender.contrast(in: field.insetBy(dx: 0, dy: 2), of: try host.capture(), windowHeight: size.height)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "The ask bar reads at \(ratio):1 in \(appearance.suffix)")
            let format = try XCTUnwrap(host.frames(labelled: L10n.string("Insert image…")).first)
            XCTAssertGreaterThanOrEqual(format.minY, size.height - ParityTheme.titleBarHeight - 1, "The tools sit in the top row")

            let range = (book.text as NSString).range(of: "now we changed it so that expired sessions are not read at all.")
            book.revise(range, instruction: "") { _, _, _ in ("expired sessions are skipped.", "Shorter") }
            await host.settle(until: { !host.frames(labelled: L10n.string("Replace")).isEmpty })
            XCTAssertFalse(host.frames(labelled: L10n.string("Keep as is")).isEmpty)
            XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Replace")))
            await host.settle(until: { book.text.contains("So expired sessions are skipped.") })
            book.flush()
            XCTAssertEqual(try String(contentsOf: book.library.folder.appending(path: "Why sign-in was slow.md"), encoding: .utf8),
                           book.text)
        }
    }

    func testTheNotesTabStaysOutOfTheCurrentDesign() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
        let (model, defaults) = try Self.makeModel(in: self)
        let book = try Self.makeBook(defaults: defaults, notes: ["Plan.md": "Plan"], in: self)
        let host = Self.makeHost(model, book: book, defaults: defaults, appearance: .light, size: NSSize(width: 1280, height: 800))
        defer { host.close() }
        host.settle(passes: 10)
        let labels = Set(host.accessibilityElements().map(\.label))
        XCTAssertFalse(labels.contains(L10n.string("Notes")))
        XCTAssertFalse(labels.contains("Plan"))
        XCTAssertFalse(book.hasListed, "The current design never reads the notes folder")
    }

    static func makeBook(defaults: UserDefaults, notes: [String: String], in test: XCTestCase) throws -> NoteBook {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-notes-render-\(UUID().uuidString)")
        test.addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Notes")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in notes { try Data(text.utf8).write(to: folder.appending(path: name)) }
        NoteFolder.remember(folder, in: defaults)
        let book = NoteBook(defaults: defaults)
        book.trash = { _ in }
        return book
    }

    static func makeHost(_ model: AppModel, book: NoteBook, defaults: UserDefaults, appearance: WindowlessRender.Appearance,
                         size: NSSize) -> WindowlessRender.Host<AnyView> {
        WindowlessRender.Host(AnyView(YardletWindowPreferences(usesVisualFixture: false) {
            MainWindow(model: model, noteBook: book).frame(width: size.width, height: size.height)
                .environment(\.colorScheme, appearance.colorScheme)
                .environment(\._accessibilityReduceMotion, true)
        }.defaultAppStorage(defaults)), size: size, appearance: appearance, alpha: 0)
    }

    static func makeModel(in test: XCTestCase) throws -> (AppModel, UserDefaults) {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-design-notes-\(UUID().uuidString)")
        test.addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("DesignNotes-\(UUID().uuidString)")))
        let model = AppModel(
            store: SessionStore(sessions: [], repository: InMemorySessionRepository(sessions: [])),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            preferences: defaults,
            transcriptRepository: FileTranscriptRepository(directoryURL: root.appending(path: "transcripts")),
            scheduleRepository: InMemoryScheduledTaskRepository(snapshot: ScheduleSnapshot(schedules: [])),
            sessionTitleResolver: { _ in nil }, sessionTitleRetryCount: 0, restoresIndexOnLaunch: false)
        return (model, defaults)
    }
}
