import Foundation

enum DesktopTarget: String, CaseIterable, Sendable {
    case macOSLocal
    case macOSRemote
    case windowsLocal
    case windowsRemote

    var isRemote: Bool { self == .macOSRemote || self == .windowsRemote }
    var isWindows: Bool { self == .windowsLocal || self == .windowsRemote }
}

enum DesktopSurface: String, CaseIterable, Sendable {
    case home
    case window
    case sidebar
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

enum DesktopSurfaceState: Equatable, Sendable {
    case unified
    case adapterOnly
    case capabilityGated
    case parallelLegacy(files: [String])
    case pendingWinUI
}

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
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteHostWindow.swift"]), windowsLocal: .unified,
                windowsRemote: .parallelLegacy(files: ["WinUI/RemoteTaskPane.swift"]))
        case .composer:
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteComposer.swift"]), windowsLocal: .unified,
                windowsRemote: .parallelLegacy(files: ["WinUI/RemoteComposer.swift"]))
        case .sidePanelFiles, .sidePanelReview:
            Row(macOSRemote: .capabilityGated, windowsLocal: .unified, windowsRemote: .capabilityGated)
        case .sessionRail:
            Row(macOSRemote: .capabilityGated, windowsLocal: .unified, windowsRemote: .pendingWinUI)
        case .sidePanelTerminal, .mail, .calendar:
            Row(macOSRemote: .capabilityGated, windowsLocal: .pendingWinUI, windowsRemote: .pendingWinUI)
        case .sidePanelBrowser:
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteBrowserPanel.swift"]),
                windowsLocal: .pendingWinUI, windowsRemote: .pendingWinUI)
        case .windowTabsAndSplits:
            Row(macOSRemote: .capabilityGated, windowsLocal: .pendingWinUI, windowsRemote: .pendingWinUI)
        case .schedules:
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteSchedules.swift"]),
                windowsLocal: .unified, windowsRemote: .pendingWinUI)
        case .settings:
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteConnectorAddSheet.swift"]),
                windowsLocal: .unified, windowsRemote: .pendingWinUI)
        case .commandPalette:
            Row(macOSRemote: .parallelLegacy(files: ["Views/Remote/RemoteCommandPalette.swift"]),
                windowsLocal: .unified, windowsRemote: .unified)
        }
    }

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
