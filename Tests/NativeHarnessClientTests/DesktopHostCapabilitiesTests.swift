import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

/// What a desktop window may do on this computer and on another (`DesktopHostCapabilities`), and where each surface
/// stands on the four windows (`DesktopSurfaceRegistry`).
@MainActor
final class DesktopHostCapabilitiesTests: XCTestCase {
    private static let hostLocalOnly: [KeyPath<DesktopHostCapabilities, Bool>] = [
        \.canPickLocalFolder, \.canManageLocalProjects, \.canImportLocalConversations, \.canSignInLocally,
        \.canManageLocalAccounts, \.canOpenLocalFilesDirectly
    ]

    func testThisComputerOffersEverySurface() {
        let local = DesktopHostCapabilities.local
        for key in Self.hostLocalOnly { XCTAssertTrue(local[keyPath: key]) }
        XCTAssertTrue(local.offersSidePanels)
        for surface in DesktopSurface.allCases {
            XCTAssertNotEqual(surface.isOffered(by: local), false, "\(surface) is not offered on this computer")
        }
    }

    /// A host offers what its snapshot answer names, never this computer's own folders, sign-ins or accounts, and a
    /// host too old to name a feature offers none of it.
    func testAnotherComputerOffersWhatItsSnapshotNames() {
        let older = DesktopHostCapabilities.remote(snapshot: RemoteResponse(re: "1"))
        XCTAssertEqual(older, DesktopHostCapabilities())
        XCTAssertFalse(older.offersSidePanels)

        var answer = RemoteResponse(re: "2")
        answer.newTask = RemoteNewTask(harness: "codex", harnessName: "Codex")
        answer.taskActions = true
        answer.scheduledTasks = true
        answer.hostSettings = true
        answer.hostMail = true
        answer.hostCalendar = true
        answer.taskRail = true
        answer.workspaceFiles = true
        answer.reviewReading = true
        answer.terminals = true
        answer.browserTabs = true
        let current = DesktopHostCapabilities.remote(snapshot: answer)
        for key in Self.hostLocalOnly { XCTAssertFalse(current[keyPath: key]) }
        XCTAssertTrue(current.canStartTasks && current.canManageTasks && current.offersWorktree)
        XCTAssertTrue(current.offersSchedules && current.offersHostSettings && current.offersHostMail
            && current.offersHostCalendar && current.offersSessionRail)
        XCTAssertTrue(current.offersFilesPanel && current.offersReviewPanel && current.offersTerminalPanel
            && current.offersBrowserPanel)
        XCTAssertFalse(current.offersHomeReply, "Home's reply is not part of the remote protocol")
        XCTAssertFalse(current.offersSplits, "Split views are not part of the remote protocol")

        answer.taskActions = false
        answer.hostMail = false
        let restricted = DesktopHostCapabilities.remote(snapshot: answer)
        XCTAssertFalse(restricted.canManageTasks)
        XCTAssertFalse(restricted.offersHostMail)
        XCTAssertTrue(restricted.canStartTasks)
    }

    /// A host's window before its first answer offers nothing but what it reads.
    func testAHostsWindowBeforeItsSnapshotOffersNothing() {
        let host = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                   clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        XCTAssertEqual(DesktopHostCapabilities.remote(host), DesktopHostCapabilities())
    }

    func testTheRegistryKeepsTheMacsWindowAsTheReference() {
        for surface in DesktopSurface.allCases {
            XCTAssertEqual(DesktopSurfaceRegistry.state(of: surface, on: .macOSLocal), .unified,
                           "\(surface) on this Mac is the reference and is drawn by its one screen")
            for target in DesktopTarget.allCases {
                let state = DesktopSurfaceRegistry.state(of: surface, on: target)
                switch state {
                case .unified:
                    break
                case .adapterOnly, .parallelLegacy:
                    XCTAssertTrue(target.isRemote, "\(surface) on \(target): only another computer's window adapts")
                case .capabilityGated:
                    XCTAssertTrue(target.isRemote, "\(surface) on \(target): this computer offers everything")
                    XCTAssertNotNil(surface.isOffered(by: .local), "\(surface) is gated by no capability")
                case .pendingWinUI:
                    XCTAssertTrue(target.isWindows, "\(surface) on \(target): only the Windows app is pending")
                }
                if case let .parallelLegacy(files) = state {
                    XCTAssertFalse(files.isEmpty, "\(surface) on \(target) names no files")
                    for file in files {
                        XCTAssertTrue(target.isWindows ? file.hasPrefix("WinUI/Remote") : file.hasPrefix("Views/Remote/"),
                                      "\(file) is not one of \(target)'s remote screens")
                    }
                }
            }
        }
    }
}
