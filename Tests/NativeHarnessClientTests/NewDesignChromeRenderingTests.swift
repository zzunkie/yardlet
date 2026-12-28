import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class NewDesignChromeRenderingTests: XCTestCase {
    private let size = NSSize(width: 1180, height: 640)

    override func setUp() async throws {
        NewDesign.isOn = true
        ThemeResolution.invalidate()
    }

    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    func testSecondaryTextInTheTopRowAndSidebarReadsAtFourAndAHalfToOne() async throws {
        let (model, sessions, defaults) = try makeModel()
        model.splits.activate(.session(sessions[0].id))
        model.splits.openInNewTab(.session(sessions[1].id))
        for appearance in WindowlessRender.Appearance.allCases {
            let host = makeHost(model, defaults: defaults, appearance: appearance)
            defer { host.close() }
            host.settle(passes: 14)
            let capture = try host.capture()
            let harness = try XCTUnwrap(frames(HarnessKind.codex.displayName, in: host).max { $0.minY < $1.minY })
            let tab = try XCTUnwrap(frames(sessions[0].title, in: host).first)
            let add = try XCTUnwrap(frames(L10n.string("Add project…"), in: host).first)
            let measured = [
                ("harness name", NSRect(x: harness.minX + 18, y: harness.minY, width: harness.width - 18, height: harness.height)),
                ("unselected tab", NSRect(x: tab.minX + 36, y: tab.minY + 4, width: tab.width - 72, height: tab.height - 8)),
                ("section title", NSRect(x: 8, y: add.minY, width: add.minX - 16, height: add.height)),
            ]
            for (name, rect) in measured {
                let ratio = contrast(in: rect, of: capture, windowHeight: size.height)
                print(String(format: "[contrast] %@ %@ %.2f:1", name, appearance.suffix, ratio))
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(name) in \(appearance.suffix) reads at \(ratio):1")
            }
        }
    }

    func testTheSidebarStaysPutWhetherTheWindowTabsShowOrNot() async throws {
        let (model, sessions, defaults) = try makeModel()
        model.mailbox.setEnabled(true)
        model.splits.activate(.session(sessions[0].id))
        let host = makeHost(model, defaults: defaults, appearance: .light)
        defer { host.close() }
        host.settle(passes: 14)
        func strip() throws -> NSRect { try XCTUnwrap(frames(L10n.string("Sidebar tabs"), in: host).first) }
        XCTAssertTrue(frames(L10n.string("Tabs"), in: host).isEmpty)
        let oneTab = try strip()
        model.splits.openInNewTab(.session(sessions[1].id))
        await host.settle(until: { !self.frames(L10n.string("Tabs"), in: host).isEmpty })
        XCTAssertEqual(try strip(), oneTab, "Showing the window tabs moved the sidebar")
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Mail")))
        await host.settle(until: { !self.frames(L10n.string("Connect your mail"), in: host).isEmpty })
        XCTAssertEqual(try strip(), oneTab, "Mail moved the sidebar")
        XCTAssertEqual(ParityTheme.windowTabBarHeight, ParityTheme.titleBarHeight)
    }

    private func contrast(in rect: NSRect, of capture: WindowlessRender.Capture, windowHeight: CGFloat) -> Double {
        let bitmap = capture.bitmap, scale = capture.backingScaleFactor
        let xs = Int((rect.minX * scale).rounded())..<Int((rect.maxX * scale).rounded())
        let ys = Int(((windowHeight - rect.maxY) * scale).rounded())..<Int(((windowHeight - rect.minY) * scale).rounded())
        var counts: [ThemeRGB: Int] = [:]
        var pixels: [ThemeRGB] = []
        for x in xs where x >= 0 && x < bitmap.pixelsWide {
            for y in ys where y >= 0 && y < bitmap.pixelsHigh {
                guard let color = bitmap.colorAt(x: x, y: y) else { continue }
                let rgb = ThemeRGB(value: Int((color.redComponent * 255).rounded()) << 16
                                   | Int((color.greenComponent * 255).rounded()) << 8 | Int((color.blueComponent * 255).rounded()))
                counts[rgb, default: 0] += 1
                pixels.append(rgb)
            }
        }
        guard let ground = counts.max(by: { $0.value < $1.value })?.key else { return 0 }
        return pixels.map { $0.contrast(with: ground) }.max() ?? 0
    }

    private func frames(_ label: String, in host: WindowlessRender.Host<AnyView>) -> [NSRect] {
        WindowlessRender.withAccessibilityTree {
            var found: [NSRect] = []
            func visit(_ node: AnyObject) {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if (child.accessibilityLabel?() ?? nil) == label, let frame = child.accessibilityFrame?() {
                        found.append(host.window.convertFromScreen(frame))
                    }
                    visit(child)
                }
            }
            visit(host.hosting)
            return found
        }
    }

    private func makeHost(_ model: AppModel, defaults: UserDefaults,
                          appearance: WindowlessRender.Appearance) -> WindowlessRender.Host<AnyView> {
        WindowlessRender.Host(AnyView(YardletWindowPreferences(usesVisualFixture: false) {
            MainWindow(model: model).frame(width: size.width, height: size.height)
                .environment(\.colorScheme, appearance.colorScheme)
                .environment(\._accessibilityReduceMotion, true)
        }.defaultAppStorage(defaults)), size: size, appearance: appearance, alpha: 0)
    }

    private func makeModel() throws -> (AppModel, [SessionRecord], UserDefaults) {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-chrome-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Yardlet", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NewDesignChrome-\(UUID().uuidString)")))
        let sessions = ["Accept trailing commas", "Fix the sidebar search"].enumerated().map { index, title in
            SessionRecord(harness: index == 0 ? .claudeCode : .codex, workspaceURL: folder,
                          runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: title, titleOrigin: .provider,
                          status: .ready, updatedAt: Date().addingTimeInterval(-Double(index) * 60))
        }
        let model = AppModel(
            store: SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions)),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            preferences: defaults,
            transcriptRepository: FileTranscriptRepository(directoryURL: root.appending(path: "transcripts")),
            sessionTitleResolver: { _ in nil },
            sessionTitleRetryCount: 0,
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        _ = model.projects.ensureProject(forRoot: folder)
        model.splits.restore(knownSessionIDs: Set(sessions.map(\.id)), fallbackSessionID: nil)
        return (model, sessions, defaults)
    }
}
