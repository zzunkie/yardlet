import Foundation

/// The four desktop windows a surface is drawn in: this computer's tasks, or another computer's, on the Mac and in the
/// Windows app.
enum DesktopTarget: String, CaseIterable, Sendable {
    case macOSLocal
    case macOSRemote
    case windowsLocal
    case windowsRemote

    var isRemote: Bool { self == .macOSRemote || self == .windowsRemote }
    var isWindows: Bool { self == .windowsLocal || self == .windowsRemote }
}

/// The main surfaces of a desktop window.
enum DesktopSurface: String, CaseIterable, Sendable {
    /// Home and New task: the projects with what their tasks need, the title and the first message.
    case home
    /// The window around the sidebar and the detail: its title bar and what the detail shows.
    case window
    case sidebar
    /// A task's conversation, request cards, notices and edit.
    case taskConversation
    case composer
    case sessionRail
    case sidePanelFiles
    case sidePanelReview
    case sidePanelTerminal
    case sidePanelBrowser
    case windowTabsAndSplits
    case mail
    case calendar
    case schedules
    case settings
    case commandPalette

    /// What a host advertises for the surface, where the surface is shown only when it does.
    func isOffered(by capabilities: DesktopHostCapabilities) -> Bool? {
        switch self {
        case .home: capabilities.canStartTasks
        case .sessionRail: capabilities.offersSessionRail
        case .sidePanelFiles: capabilities.offersFilesPanel
        case .sidePanelReview: capabilities.offersReviewPanel
        case .sidePanelTerminal: capabilities.offersTerminalPanel
        case .sidePanelBrowser: capabilities.offersBrowserPanel
        case .windowTabsAndSplits: capabilities.offersSplits
        case .mail: capabilities.offersHostMail
        case .calendar: capabilities.offersHostCalendar
        case .schedules: capabilities.offersSchedules
        case .settings: capabilities.offersHostSettings
        case .window, .sidebar, .taskConversation, .composer, .commandPalette: nil
        }
    }
}

/// How a target draws a surface now.
enum DesktopSurfaceState: Equatable, Sendable {
    /// The platform's one screen, from the engine's projections.
    case unified
    /// The platform's one screen, fed for this target by an adapter (`TaskSource`, `RemoteSidebarMirror`).
    case adapterOnly
    /// The platform's one screen, shown where the host offers it (`DesktopSurface.isOffered(by:)`).
    case capabilityGated
    /// A screen of the target's own beside the local one, in these files (paths under `Sources/NativeHarnessClient/`).
    /// Each is listed in `SurfaceParityLintTests` and may only go.
    case parallelLegacy(files: [String])
    /// Not drawn in the Windows app yet.
    case pendingWinUI
}

/// Where each desktop surface stands on each target (docs/ARCHITECTURE.md, "Desktop cross-surface parity"). The Mac's
/// own window is the reference: every surface there is `unified`. A surface moves toward `unified` and never back to a
/// screen of its own; `SurfaceParityLintTests` checks that the parallel files named here are the ones it allows.
enum DesktopSurfaceRegistry {
    struct Row: Equatable, Sendable {
        var macOSLocal: DesktopSurfaceState = .unified
        var macOSRemote: DesktopSurfaceState
        var windowsLocal: DesktopSurfaceState
        var windowsRemote: DesktopSurfaceState

        func state(on target: DesktopTarget) -> DesktopSurfaceState {
            switch target {
            case .macOSLocal: macOSLocal
            case .macOSRemote: macOSRemote
            case .windowsLocal: windowsLocal
            case .windowsRemote: windowsRemote
            }
        }
    }

    static func state(of surface: DesktopSurface, on target: DesktopTarget) -> DesktopSurfaceState {
        row(surface).state(on: target)
    }

    static func row(_ surface: DesktopSurface) -> Row {
        switch surface {
        case .home:
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteNewTaskView.swift"]), windowsLocal: .unified,
                windowsRemote: .parallelLegacy(files: ["WinUI/RemoteNewTaskPane.swift"]))
        case .window:
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteHostWindow.swift"]), windowsLocal: .unified,
                windowsRemote: .parallelLegacy(files: ["WinUI/RemoteHostWindow.swift"]))
        case .sidebar:
            Row(macOSRemote: .adapterOnly, windowsLocal: .unified, windowsRemote: .adapterOnly)
        case .taskConversation:
            // The Mac's `RemoteTaskView` is in its host window's file.
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteHostWindow.swift"]), windowsLocal: .unified,
                windowsRemote: .parallelLegacy(files: ["WinUI/RemoteTaskPane.swift"]))
        case .composer:
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteComposer.swift"]), windowsLocal: .unified,
                windowsRemote: .parallelLegacy(files: ["WinUI/RemoteComposer.swift"]))
        case .sessionRail, .sidePanelFiles, .sidePanelReview, .sidePanelTerminal, .mail, .calendar:
            Row(macOSRemote: .capabilityGated, windowsLocal: .pendingWinUI, windowsRemote: .pendingWinUI)
        case .sidePanelBrowser:
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteBrowserPanel.swift"]),
                windowsLocal: .pendingWinUI, windowsRemote: .pendingWinUI)
        case .windowTabsAndSplits:
            // Another Mac's window keeps tabs and offers no splits.
            Row(macOSRemote: .capabilityGated, windowsLocal: .pendingWinUI, windowsRemote: .pendingWinUI)
        case .schedules:
            // A host that edits schedules gets the Mac's own list; an older one the read-only list of its own.
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteSchedules.swift"]),
                windowsLocal: .pendingWinUI, windowsRemote: .pendingWinUI)
        case .settings:
            // The host's Settings use the Mac's sections; adding a connector there has a sheet of its own.
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteConnectorAddSheet.swift"]),
                windowsLocal: .unified, windowsRemote: .pendingWinUI)
        case .commandPalette:
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteCommandPalette.swift"]),
                windowsLocal: .pendingWinUI, windowsRemote: .pendingWinUI)
        }
    }

    /// Every file a target's screen of its own is in.
    static var parallelLegacyFiles: Set<String> {
        var files = Set<String>()
        for surface in DesktopSurface.allCases {
            for target in DesktopTarget.allCases {
                if case let .parallelLegacy(paths) = state(of: surface, on: target) { files.formUnion(paths) }
            }
        }
        return files
    }
}
