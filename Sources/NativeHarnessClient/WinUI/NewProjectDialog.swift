import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class NewProjectDialog {
    private let request: NewProjectRequest
    private let windowHandle: () -> UInt64
    private let name = TextBox()
    private let folders = ProjectFolderList()
    private var otherRoots: [URL]

    init(request: NewProjectRequest, windowHandle: @escaping () -> UInt64) {
        self.request = request
        self.windowHandle = windowHandle
        otherRoots = request.otherRoots
    }

    func show(in owner: FrameworkElement, create: @escaping @MainActor (String, [URL]) -> Void) {
        name.header = SettingsGroup.text(L10n.string("Project name"))
        name.text = request.name
        DroppedWords.take(on: name)
        try? AutomationProperties.setName(name, L10n.string("Project name"))
        name.loaded.addHandler { sender, _ in
            guard let field = sender as? TextBox else { return }
            try? field.selectAll()
            _ = try? field.focus(.programmatic)
        }
        let content = ConnectorSetupParts.column(spacing: ProjectFolderList.spacing, [name, folders.view])
        content.width = ContentDialog.width(ProjectFolderList.width, over: owner.xamlRoot)
        folders.onChange = { [weak self] in self?.change($0) }
        draw()

        let dialog = ContentDialog()
        dialog.title = L10n.string("New project")
        dialog.content = ConnectorSetupParts.scrolling(content)
        dialog.primaryButtonText = L10n.string("Create")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.place(over: owner.xamlRoot)
        let opened = name.text
        Task {
            let result = await DialogLeaving.answer(of: dialog) { [self] in
                name.text != opened || otherRoots != request.otherRoots
            }
            guard result == .primary else { return }
            create(name.text, otherRoots)
        }
    }

    private func change(_ change: ProjectFolderList.Change) {
        switch change {
        case .add: return addFolder()
        case let .remove(folder): otherRoots.removeAll { Project.isSamePath($0, folder) }
        case .makePrimary: return
        }
        draw()
    }

    private func addFolder() {
        Task {
            guard let chosen = await WindowsFolderPicker.chooseItems(window: windowHandle(), title: L10n.string("Add folder"),
                                                                     folders: true) else { return }
            for folder in chosen.map(\.standardizedFileURL)
            where !Project.isSamePath(folder, request.primaryRoot) && !otherRoots.contains(where: { Project.isSamePath($0, folder) }) {
                otherRoots.append(folder)
            }
            draw()
        }
    }

    private func draw() {
        folders.show([.init(folder: request.primaryRoot, isPrimary: true)] + otherRoots.map {
            .init(folder: $0, canRemove: request.canRemove($0))
        })
    }
}
