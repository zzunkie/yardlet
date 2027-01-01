import Foundation
import UWP
import WinUI

@MainActor
final class NotesFolderRow {
    let view: StackPanel
    private let model: AppModel
    private let windowHandle: @MainActor () -> UInt64
    private let place: TextBlock
    private let refusal = ConnectorSetupParts.problem()
    private var isChoosing = false
    var books: @MainActor () -> [NoteBook] = { [] }

    init(model: AppModel, windowHandle: @escaping @MainActor () -> UInt64) {
        self.model = model
        self.windowHandle = windowHandle
        let pressed = Pressed(), group = SettingsGroup()
        let change = SettingsGroup.button(L10n.string("Change…")) { pressed.action() }
        try? AutomationProperties.setName(change, L10n.string("Notes folder") + ", " + L10n.string("Change…"))
        let (row, words) = SettingsGroup.row(title: L10n.string("Notes folder"),
                                             description: L10n.string("Your notes are saved here as Markdown files."),
                                             control: change)
        place = words
        group.append(ConnectorSetupParts.column(spacing: 6, [row, refusal]))
        view = ConnectorSetupParts.column(spacing: 0, [SettingsGroup.groupTitle(L10n.string("Notes")), group.view])
        pressed.action = { [weak self] in self?.choose() }
        view.loaded.addHandler { [weak self] _, _ in self?.refresh() }
    }

    func refresh() {
        let folder = NoteFolder.resolve(in: model.preferences, projectRoots: NotesFolderChoice.roots(of: model))
        WholeWords.show(L10n.string("Your notes are saved here as Markdown files.") + "\n" + folder.nativePath, in: place)
    }

    private func choose() {
        guard !isChoosing else { return }
        isChoosing = true
        Task { [weak self] in
            guard let window = self?.windowHandle() else { return }
            let folder = await WindowsFolderPicker.chooseFolder(window: window, title: L10n.string("Notes folder"))
            guard let self else { return }
            self.isChoosing = false
            guard let folder else { return }
            let refused = NotesFolderChoice.choose(folder, for: self.books(), in: self.model.preferences,
                                                   projectRoots: NotesFolderChoice.roots(of: self.model))
            self.refresh()
            guard let refused else {
                QAEventLog.shared.write("settings: another notes folder")
                return ConnectorSetupParts.show(nil, in: self.refusal)
            }
            ConnectorSetupParts.tell(refused, in: self.refusal)
        }
    }

    private final class Pressed {
        var action: @MainActor () -> Void = {}
    }
}

@MainActor
enum NotesFolderChoice {
    static func roots(of model: AppModel) -> [URL] { model.projects.projects.flatMap(\.roots) }

    static func choose(_ folder: URL, for books: [NoteBook], in defaults: UserDefaults, projectRoots: [URL]) -> String? {
        for book in books { book.flush() }
        guard !books.contains(where: \.hasUnsavedEdits) else {
            return L10n.string("Some notes have edits that aren't saved yet. Open them and save or close them first.")
        }
        if let problem = NoteFolder.problem(choosing: folder, projectRoots: projectRoots) { return problem.localizedDescription }
        for book in books { book.close() }
        NoteFolder.remember(folder, in: defaults)
        for book in books where book.hasListed { book.refresh() }
        return nil
    }
}
