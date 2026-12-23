import Foundation
import UWP
import WinUI

@MainActor
final class SidePanelFrame {
    let view = Grid()
    var preferences: @MainActor () -> TaskWorkspacePreferences = { TaskWorkspacePreferences() }
    var keep: @MainActor (TaskWorkspacePreferences) -> Void = { _ in }
    var keepsRail: @MainActor () -> Bool = { false }
    var onClose: @MainActor () -> Void = {}
    private(set) var hasKeyboard = false
    private let grip: SidePanelGrip
    private let slot = Border()
    private let main = ColumnDefinition()
    private var beforeDrag: TaskWorkspacePreferences?

    var isShown: Bool { slot.visibility == .visible }

    init(beside element: UIElement) {
        grip = SidePanelGrip(in: view)
        main.width = SidebarStyle.star
        view.columnDefinitions.append(main)
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.auto])
        view.children.append(element)
        for (index, part) in [grip.view, slot].enumerated() {
            try? Grid.setColumn(part, Int32(index + 1))
            view.children.append(part)
            part.visibility = .collapsed
        }
        slot.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        slot.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        grip.width = { [weak self] in self?.slot.width ?? 0 }
        grip.onDrag = { [weak self] in self?.dragged(to: $0) }
        grip.onEnd = { [weak self] in self?.beforeDrag = nil }
        grip.onReset = { [weak self] in
            guard let self else { return }
            var standard = self.preferences()
            standard.panelWidthRatio = nil
            standard.panelWidth = TaskWorkspaceSizes.defaultPanelWidth
            self.keep(standard)
            self.fit()
        }
    }

    func clear() {
        slot.child = nil
    }

    func show(_ element: UIElement?) {
        slot.child = element
        grip.view.visibility = element == nil ? .collapsed : .visible
        slot.visibility = grip.view.visibility
        fit()
    }

    private func dragged(to width: Double) {
        let before = beforeDrag ?? preferences()
        guard width >= SidePanelWidth.closingWidth else {
            keep(before)
            grip.cancel()
            return onClose()
        }
        beforeDrag = before
        let area = view.actualWidth
        let fitting = SidePanelWidth.clamped(width, areaWidth: area)
        var next = preferences()
        next.panelWidthRatio = SidePanelWidth.ratio(width: fitting, areaWidth: area)
        next.panelWidth = Double(fitting)
        keep(next)
        fit()
    }

    func fit() {
        guard isShown else {
            main.width = SidebarStyle.star
            return
        }
        let width = view.actualWidth
        guard width > 0 else { return }
        let layout = TaskSidePanelLayout(area: width, height: view.actualHeight, preferences: preferences(),
                                         keepsRail: keepsRail())
        grip.isEnabled = layout.isResizable
        slot.width = layout.panel
        main.width = layout.conversationShown ? SidebarStyle.star : SidebarStyle.pixels(0)
        grip.view.visibility = layout.conversationShown ? .visible : .collapsed
    }
}
