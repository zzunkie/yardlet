import Foundation
import XCTest
@testable import NativeHarnessClient

/// Keeps the four desktop windows on one set of screens (docs/ARCHITECTURE.md, "Desktop cross-surface parity" and
/// "Checks that only tighten"): another computer's window draws the platform's own screens through an adapter, not a
/// screen of its own, and the engine's projections reach the Mac's views and the Windows app alike. The existing
/// exceptions are listed here and may only shrink.
final class SurfaceParityLintTests: XCTestCase {
    /// Another computer's screens of their own beside the local ones, which `DesktopSurfaceRegistry` names too. Remove
    /// an entry when its screen gives way to the local one, and lower the ceiling with it; never add one.
    private static let allowedParallelRemoteScreens: Set<String> = [
        "Views/Remote/RemoteBrowserPanel.swift",
        "Views/Remote/RemoteCommandPalette.swift",
        "Views/Remote/RemoteComposer.swift",
        "Views/Remote/RemoteConnectorAddSheet.swift",
        "Views/Remote/RemoteHostWindow.swift",
        "Views/Remote/RemoteNewTaskView.swift",
        "Views/Remote/RemoteSchedules.swift",
        "WinUI/RemoteComposer.swift",
        "WinUI/RemoteHostWindow.swift",
        "WinUI/RemoteNewTaskPane.swift",
        "WinUI/RemoteTaskPane.swift"
    ]

    /// Lower this when an entry leaves the list above; never raise it.
    private static let parallelRemoteScreenCeiling = 11

    /// The remote files that draw a local screen from the host's facts, or that only a remote window has (connecting,
    /// its banner and footer, Settings › Remote). A new remote file goes here only when it is one of these.
    private static let remoteAdapters: Set<String> = [
        "Views/Remote/RemoteAccountMacList.swift",
        "Views/Remote/RemoteComposerMentionChips.swift",
        "Views/Remote/RemoteConnectWindow.swift",
        "Views/Remote/RemoteFilesPane.swift",
        "Views/Remote/RemoteHostCalendar.swift",
        "Views/Remote/RemoteHostMail.swift",
        "Views/Remote/RemoteHostModel+FileRewind.swift",
        "Views/Remote/RemoteReviewPane.swift",
        "Views/Remote/RemoteSchedules+Editing.swift",
        "Views/Remote/RemoteSettingsAccounts.swift",
        "Views/Remote/RemoteTaskAccounts.swift",
        "Views/Remote/RemoteTaskActionAlerts.swift",
        "Views/Remote/RemoteTaskHeaderActions.swift",
        "Views/Remote/RemoteTaskNoticeLines.swift",
        "Views/Remote/RemoteTaskRail.swift",
        "Views/Remote/RemoteTerminalPane.swift",
        "Views/Remote/RemoteUsageReset.swift",
        "WinUI/RemoteConnectionBanner.swift",
        "WinUI/RemoteHostFooter.swift",
        "WinUI/RemoteSettingsPane.swift"
    ]

    /// The engine's projections that decide what a desktop screen shows; the Mac's views read each of them, and so
    /// does the Windows app unless it is listed in `windowsPendingProjections`.
    private static let desktopProjections = Set([
        "AccountListProjection",
        "BackgroundTasksProjection",
        "ComposerSessionOptionsProjection",
        "ConversationFileChangeProjection",
        "NewTaskHomeListsProjection",
        "NotificationApprovalProjection",
        "PermissionRequestPreviewProjection",
        "RemoteTaskProjection",
        "RemoteTurnProjection",
        "SidebarProjection",
        "SidebarTaskIndicatorProjection",
        "TaskAttentionProjection",
        "TaskNavigationProjection",
        "TranscriptRecoveryProjection"
    ]).union(windowsPendingProjections)

    /// Projections the Windows app does not read yet. Remove an entry when it does; never add one.
    private static let windowsPendingProjections: Set<String> = [
        "DeskProjection",
        "NewTaskModelProjection",
        "RemoteHostSettingsProjection",
        "RemoteRailProjection",
        "RemoteTaskSettingsProjection",
        "SessionTitleProjection",
        "SettingsSectionNavigationProjection",
        "SidebarWorktreeProjection",
        "TaskSurfaceNavigationProjection",
        "WindowTabProjection"
    ]

    func testNoNewParallelRemoteScreens() throws {
        let files = try Self.remoteScreenFiles()
        XCTAssertTrue(files.contains("Views/Remote/RemoteHostWindow.swift"), "The Mac's remote screens were not scanned")
        XCTAssertTrue(files.contains("WinUI/RemoteHostWindow.swift"), "The Windows app's remote screens were not scanned")
        XCTAssertTrue(Self.allowedParallelRemoteScreens.isDisjoint(with: Self.remoteAdapters),
                      "A remote file is listed both as a screen of its own and as an adapter")
        for path in files.sorted() where !Self.allowedParallelRemoteScreens.contains(path) {
            XCTAssertTrue(Self.remoteAdapters.contains(path),
                "\(path) is a new remote screen. Draw the local screen from the host's facts (TaskSource, "
                    + "DesktopHostCapabilities) and list the file in remoteAdapters; a screen of its own is not allowed.")
        }
        XCTAssertLessThanOrEqual(Self.allowedParallelRemoteScreens.count, Self.parallelRemoteScreenCeiling,
                                 "The allowed parallel remote screens grew")
    }

    func testAllowedParallelRemoteScreensOnlyShrink() throws {
        let files = try Self.remoteScreenFiles()
        for path in Self.allowedParallelRemoteScreens.union(Self.remoteAdapters).sorted() where !files.contains(path) {
            XCTFail("\(path) is gone; remove it from \(Self.allowedParallelRemoteScreens.contains(path) ? "allowedParallelRemoteScreens and DesktopSurfaceRegistry" : "remoteAdapters")")
        }
        XCTAssertEqual(Self.allowedParallelRemoteScreens.count, Self.parallelRemoteScreenCeiling,
                       "The allowed parallel remote screens shrank; lower parallelRemoteScreenCeiling to match")
    }

    func testEngineProjectionsAdoptedAcrossDesktopPlatforms() throws {
        let mac = try Self.code(in: ["Views/"])
        let windows = try Self.code(in: ["WinUI/"])
        XCTAssertTrue(Self.windowsPendingProjections.isSubset(of: Self.desktopProjections))
        for name in Self.desktopProjections.sorted() {
            XCTAssertTrue(Self.references(name, in: mac), "\(name) is not read by the Mac's views")
            let onWindows = Self.references(name, in: windows)
            if Self.windowsPendingProjections.contains(name) {
                XCTAssertFalse(onWindows, "The Windows app reads \(name) now; remove it from windowsPendingProjections")
            } else {
                XCTAssertTrue(onWindows, "\(name) is not read by the Windows app. Draw its surface from the projection; "
                    + "listing it in windowsPendingProjections is not allowed")
            }
        }
    }

    func testSurfaceRegistryMatchesFilesAndAllowlists() throws {
        let files = try Self.remoteScreenFiles()
        let registered = DesktopSurfaceRegistry.parallelLegacyFiles
        XCTAssertEqual(registered, Self.allowedParallelRemoteScreens,
                       "DesktopSurfaceRegistry's parallel files and allowedParallelRemoteScreens differ")
        for path in registered.sorted() {
            XCTAssertTrue(files.contains(path), "DesktopSurfaceRegistry names \(path), which does not exist")
        }
    }

    func testTheReferenceScannerSkipsComments() {
        let sample = """
        // SidebarProjection in a comment
        /// `DeskProjection` in documentation
        let rows = SidebarProjectionRows()
        let lists = NewTaskHomeListsProjection.lists(for: model)
        """
        let code = Self.strippingComments(sample)
        XCTAssertFalse(Self.references("SidebarProjection", in: code))
        XCTAssertFalse(Self.references("DeskProjection", in: code))
        XCTAssertTrue(Self.references("NewTaskHomeListsProjection", in: code))
    }

    // MARK: Sources

    private static var root: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/NativeHarnessClient", directoryHint: .isDirectory).standardizedFileURL
    }

    /// The Mac's remote screens (everything in `Views/Remote/`) and the Windows app's (`WinUI/Remote*.swift`), by path
    /// under `Sources/NativeHarnessClient/`.
    private static func remoteScreenFiles() throws -> Set<String> {
        Set(try swiftFiles(in: ["Views/Remote/", "WinUI/"]).keys.filter {
            $0.hasPrefix("Views/Remote/") || $0.hasPrefix("WinUI/Remote")
        })
    }

    private static func code(in folders: [String]) throws -> String {
        try swiftFiles(in: folders).values.map(strippingComments).joined(separator: "\n")
    }

    private static func swiftFiles(in folders: [String]) throws -> [String: String] {
        let rootPath = root.path(percentEncoded: false)
        var sources: [String: String] = [:]
        for folder in folders {
            let directory = root.appending(path: folder, directoryHint: .isDirectory)
            guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let path = String(url.standardizedFileURL.path(percentEncoded: false).dropFirst(rootPath.count))
                sources[path] = try String(contentsOf: url, encoding: .utf8)
            }
        }
        return sources
    }

    private static func strippingComments(_ source: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    private static func references(_ name: String, in code: String) -> Bool {
        code.range(of: #"\b\#(name)\b"#, options: .regularExpression) != nil
    }
}
