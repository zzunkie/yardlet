import Foundation
import UWP
import WinSDK
import WinUI

@MainActor
final class TaskKeys {
    var shown: () -> (selection: WindowItem, session: SessionRecord?) = { (.home, nil) }
    var activate: (WindowItem) -> Void = { _ in }
    var newTask: () -> Void = {}
    var openModelMenu: () -> Void = {}

    private let model: AppModel
    private let sidebar: TaskSidebar
    private let actions: TaskActions

    init(model: AppModel, sidebar: TaskSidebar, actions: TaskActions) {
        self.model = model
        self.sidebar = sidebar
        self.actions = actions
    }

    func install(on element: UIElement) {
        element.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, let action = self.action(for: args.key) else { return }
            args.handled = true
            action()
        }
    }

    private func action(for key: UWP.VirtualKey) -> (@MainActor () -> Void)? {
        let control = Self.isDown(VK_CONTROL), shift = Self.isDown(VK_SHIFT), alt = Self.isDown(VK_MENU)
        if alt, Self.isDown(VK_RMENU) { return nil }
        switch (key.rawValue, control, shift, alt) {
        case (UWP.VirtualKey.n.rawValue, true, false, false):
            return { [weak self] in self?.newTask() }
        case (219, true, true, false):
            return { [weak self] in self?.go(\.previousRow) }
        case (221, true, true, false):
            return { [weak self] in self?.go(\.nextRow) }
        case (UWP.VirtualKey.a.rawValue, true, false, true):
            return { [weak self] in
                guard let self, let id = self.targets().sessionNeedingAttention else { return }
                self.activate(.session(id))
            }
        case (UWP.VirtualKey.p.rawValue, true, false, true):
            return { [weak self] in
                guard let self, case let .session(id, _)? = self.targets().pin else { return }
                self.actions.togglePinned(id)
            }
        case (UWP.VirtualKey.u.rawValue, true, true, false):
            return { [weak self] in
                guard let self, let id = self.targets().markUnread else { return }
                self.actions.markUnread(id)
            }
        case (UWP.VirtualKey.a.rawValue, true, true, false):
            return { [weak self] in
                guard let self, let id = self.targets().archive else { return }
                self.actions.archive(id)
            }
        case (UWP.VirtualKey.m.rawValue, true, true, false):
            return { [weak self] in self?.openModelMenu() }
        case (UWP.VirtualKey.f2.rawValue, false, false, false):
            return { [weak self] in
                guard let self, let id = self.targets().archive else { return }
                self.actions.rename(id)
            }
        default:
            return nil
        }
    }

    private func targets() -> TaskCommandTargets {
        let (selection, session) = shown()
        return TaskCommandTargets.make(
            layout: sidebar.layout, selection: selection, shownSession: session,
            sidebarSessions: model.sidebarSessions, splits: [], details: model.taskAttentionDetails,
            shellBusy: model.shellBusySessionIDs)
    }

    private func go(_ row: KeyPath<TaskCommandTargets, WindowItem?>) {
        guard let item = targets()[keyPath: row] else { return }
        activate(item)
    }

    private static func isDown(_ key: Int32) -> Bool {
        GetKeyState(key) < 0
    }
}
