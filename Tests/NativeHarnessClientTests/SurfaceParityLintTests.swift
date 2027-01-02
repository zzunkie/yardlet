import Foundation
import XCTest
@testable import NativeHarnessClient

final class SurfaceParityLintTests: XCTestCase {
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

    private static let parallelRemoteScreenCeiling = 11

    private static let remoteAdapters: Set<String> = [
        "Views/Remote/RemoteAccountMacList.swift",
        "Views/Remote/RemoteComposerMentionChips.swift",
        "Views/Remote/RemoteConnectWindow.swift",
        "Views/Remote/RemoteFilesPane.swift",
        "Views/Remote/RemoteHarnessSwitchServices.swift",
        "Views/Remote/RemoteHostCalendar.swift",
        "Views/Remote/RemoteHostMail.swift",
        "Views/Remote/RemoteHostModel+FileRewind.swift",
        "Views/Remote/RemoteHostShellDesign.swift",
        "Views/Remote/RemoteInlineTask.swift",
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
        "WinUI/RemoteBrowserPage.swift",
        "WinUI/RemoteBrowserPane.swift",
        "WinUI/RemoteConnectionBanner.swift",
        "WinUI/RemoteConnectorDialog.swift",
        "WinUI/RemoteHarnessSwitch.swift",
        "WinUI/RemoteHostArchivePane.swift",
        "WinUI/RemoteHostDetail.swift",
        "WinUI/RemoteHostFooter.swift",
        "WinUI/RemoteHostPresence.swift",
        "WinUI/RemoteHostRail.swift",
        "WinUI/RemoteHostSettingsPane.swift",
        "WinUI/RemoteHostSight.swift",
        "WinUI/RemoteHostTabBar.swift",
        "WinUI/RemotePageKeys.swift",
        "WinUI/RemotePagePictures.swift",
        "WinUI/RemoteRailFeed.swift",
        "WinUI/RemoteScheduleDesk.swift",
        "WinUI/RemoteSettingsPane.swift",
        "WinUI/RemoteSharpPage.swift",
        "WinUI/RemoteShrunkPage.swift"
    ]

    private static let desktopProjections = Set([
        "AccountListProjection",
        "BackgroundTasksProjection",
        "ConnectorSettingsProjection",
        "ComposerSessionOptionsProjection",
        "ConversationFileChangeProjection",
        "NewTaskHomeListsProjection",
        "NotificationApprovalProjection",
        "PermissionRequestPreviewProjection",
        "RemoteHostSettingsProjection",
        "RemoteRailProjection",
        "RemoteTaskProjection",
        "RemoteTaskSettingsProjection",
        "RemoteTurnProjection",
        "ScheduledTaskDetailProjection",
        "SessionTitleProjection",
        "SettingsSectionNavigationProjection",
        "SidebarProjection",
        "SidebarTaskIndicatorProjection",
        "SidebarWorktreeProjection",
        "TaskAttentionProjection",
        "TaskNavigationProjection",
        "TaskSurfaceNavigationProjection",
        "TranscriptRecoveryProjection"
    ]).union(windowsPendingProjections)

    private static let windowsPendingProjections: Set<String> = [
        "NewTaskModelProjection"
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

    private static let windowsCapabilityReads: [DesktopSurface: String] = [
        .sidePanelFiles: "offersFilesPanel",
        .sidePanelReview: "offersReviewPanel",
        .sidePanelTerminal: "offersTerminals",
        .sidePanelBrowser: "offersBrowserPanel",
        .schedules: "offersSchedules",
        .settings: "offersHostSettings"
    ]

    func testWindowsRemoteSurfacesReadTheirCapability() throws {
        let windows = try Self.code(in: ["WinUI/"])
        for surface in DesktopSurface.allCases
        where DesktopSurfaceRegistry.state(of: surface, on: .windowsRemote) == .capabilityGated {
            guard let capability = Self.windowsCapabilityReads[surface] else {
                XCTFail("\(surface) is gated on Windows; name the capability the Windows app reads for it")
                continue
            }
            XCTAssertTrue(Self.references(capability, in: windows),
                          "\(surface) is gated on Windows, but the Windows app does not read \(capability)")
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

    private static var root: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/NativeHarnessClient", directoryHint: .isDirectory).standardizedFileURL
    }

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
