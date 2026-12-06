import Foundation
import Observation

enum TaskFocusTarget: Equatable {
    case chat, diff, terminal, browser, sideChat, files, features, permissions, intelligence, taskActions
    case launcher, taskTab
    case modelMenu

    static func destination(for surface: TaskSurface,
                            panels: TaskSurfaceNavigationProjection.PanelState) -> Self {
        switch surface {
        case .chat: return .chat
        case .diff where panels.trailingSurfaceID == "diff": return .diff
        case .browser where TaskSurfaceNavigationProjection.browserKey(inTab: panels.trailingSurfaceID) != nil: return .browser
        case .terminal where panels.showsTerminal: return .terminal
        default: return visibleContent(in: panels)
        }
    }

    static func visibleContent(in panels: TaskSurfaceNavigationProjection.PanelState) -> Self {
        if panels.trailingSurfaceID == TaskSurfaceNavigationProjection.terminalID { return .terminal }
        if panels.trailingSurfaceID == "files" || TaskSurfaceNavigationProjection.filePath(inTab: panels.trailingSurfaceID) != nil { return .files }
        if panels.trailingSurfaceID == "sideChat" { return .sideChat }
        if TaskSurfaceNavigationProjection.browserKey(inTab: panels.trailingSurfaceID) != nil { return .browser }
        if panels.trailingSurfaceID == "diff" { return .diff }
        if panels.trailingSurfaceID == TaskSurfaceNavigationProjection.launcherID { return .launcher }
        if let shown = panels.trailingSurfaceID, TaskSurfaceNavigationProjection.taskID(inTab: shown) != nil {
            return .taskTab
        }
        return panels.isTerminalPresented ? .terminal : .chat
    }
}

@MainActor @Observable
final class TaskKeyboardFocus {
    struct Request: Equatable {
        let id = UUID()
        let target: TaskFocusTarget
    }
    private(set) var request: Request?
    @ObservationIgnored private var modalReturnTarget: TaskFocusTarget?

    func move(to target: TaskFocusTarget) { request = Request(target: target) }

    @discardableResult
    func consume(_ candidate: Request) -> Bool {
        guard request == candidate else { return false }
        request = nil
        return true
    }

    func rememberModalReturn(to target: TaskFocusTarget) { modalReturnTarget = target }

    func returnFromModal() {
        guard let target = modalReturnTarget else { return }
        modalReturnTarget = nil
        move(to: target)
    }

    func cancel() {
        request = nil
        modalReturnTarget = nil
    }
}
