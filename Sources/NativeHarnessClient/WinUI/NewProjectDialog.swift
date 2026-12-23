import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class NewProjectDialog {
    private static let width: Double = 460
    private let request: NewProjectRequest
    private let windowHandle: () -> UInt64
    private let name = TextBox()
    private let folders = StackPanel()
    private var otherRoots: [URL]

    init(request: NewProjectRequest, windowHandle: @escaping () -> UInt64) {
        self.request = request
        self.windowHandle = windowHandle
        otherRoots = request.otherRoots
    }

    func show(in owner: FrameworkElement, create: @escaping @MainActor (String, [URL]) -> Void) {
        let content = StackPanel()
        content.spacing = 12
        content.width = Self.width
        name.header = L10n.string("Project name")
        name.text = request.name
        try? AutomationProperties.setName(name, L10n.string("Project name"))
        name.loaded.addHandler { sender, _ in
            guard let field = sender as? TextBox else { return }
            try? field.selectAll()
            _ = try? field.focus(.programmatic)
        }
        content.children.append(name)
        content.children.append(SettingsGroup.text(L10n.string("Root folders"), isTitle: true))
        folders.spacing = 4
        content.children.append(folders)
        content.children.append(SettingsGroup.text(
            L10n.string("A task runs in the primary folder. The other folders are passed to the harness.")))
        content.children.append(SettingsGroup.button(L10n.string("Add folder…")) { [weak self] in self?.addFolder() })
        draw()

        let dialog = ContentDialog()
        dialog.title = L10n.string("New project")
        dialog.content = content
        dialog.primaryButtonText = L10n.string("Create")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.xamlRoot = owner.xamlRoot
        dialog.requestedTheme = owner.actualTheme
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            create(name.text, otherRoots)
        }
    }

    private func addFolder() {
        guard let folder = WindowsFolderPicker.chooseFolder(window: windowHandle(), title: L10n.string("Add folder"))?
            .standardizedFileURL else { return }
        guard !Project.isSamePath(folder, request.primaryRoot),
              !otherRoots.contains(where: { Project.isSamePath($0, folder) }) else { return }
        otherRoots.append(folder)
        draw()
    }

    private func draw() {
        folders.children.clear()
        folders.children.append(row(request.primaryRoot, end: Self.primaryMark()))
        for root in otherRoots {
            let remove = request.canRemove(root) ? SettingsGroup.button(L10n.string("Remove folder")) { [weak self] in
                self?.otherRoots.removeAll { Project.isSamePath($0, root) }
                self?.draw()
            } : nil
            folders.children.append(row(root, end: remove))
        }
    }

    private func row(_ root: URL, end: FrameworkElement?) -> Grid {
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let path = SettingsGroup.text(root.nativePath)
        path.textWrapping = .noWrap
        path.textTrimming = .characterEllipsis
        path.verticalAlignment = .center
        try? ToolTipService.setToolTip(path, root.nativePath)
        row.children.append(path)
        if let end {
            end.verticalAlignment = .center
            try? Grid.setColumn(end, 1)
            row.children.append(end)
        }
        return row
    }

    private static func primaryMark() -> TextBlock {
        SettingsGroup.text(L10n.string("Primary folder"))
    }
}
