import Foundation
import UWP
import WinUI

@MainActor
final class WorkspaceFileBar {
    struct File: Equatable {
        let path: String
        var page: URL?
        var view: WorkspaceFileView?
        var allowsPreview = true
    }

    let view = Border()
    let save = ConversationStyle.grayButton(L10n.string("Save")) {}
    let discard = WorkspaceFileBar.button("\u{E7A7}", "Discard changes")
    let web = WorkspaceFileBar.button("\u{E774}", "Open in the browser panel")
    let list = WorkspaceFileBar.button(ComposerParts.Glyph.folder, "Files")
    let refresh = WorkspaceFileBar.button(ConversationStyle.Glyph.sync, "Refresh")
    var choose: @MainActor (WorkspaceFileView) -> Void = { _ in }
    private(set) var file: File?
    var isChoosing: Bool { KeptKeyboard(in: segments.content as? UIElement) != nil || other.focusState != .unfocused }
    private let name = Border()
    private let segments = ContentControl()
    private let other = ConversationStyle.grayButton("") {}
    private let namesFile: Bool
    private var chosen: WorkspaceFileView?
    private var isDirty = false
    private lazy var waiting = (save: WaitingButton(save), discard: WaitingButton(discard))

    init(namesFile: Bool) {
        self.namesFile = namesFile
        segments.isTabStop = false
        try? ToolTipService.setToolTip(save, L10n.string("Save") + " (Ctrl+S)")
        try? ToolTipService.setToolTip(other, L10n.string("File view"))
        let controls = ConversationStyle.row([segments, other, waiting.save.view, waiting.discard.view, web, list, refresh],
                                             spacing: 8)
        for part in [segments, other, save, waiting.save.view] as [FrameworkElement] { part.verticalAlignment = .center }
        let bar = Grid()
        bar.columnSpacing = 8
        SidebarStyle.columns(bar, [SidebarStyle.star, SidebarStyle.auto])
        try? Grid.setColumn(controls, 1)
        bar.children.append(name)
        bar.children.append(controls)
        view.child = bar
        view.background = SidebarStyle.clear
        view.padding = Thickness(left: 8, top: 4, right: 8, bottom: 4)
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        view.visibility = .collapsed
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        other.click.addHandler { [weak self] _, _ in
            guard let self, let chosen = self.chosen else { return }
            self.choose(Self.other(than: chosen))
        }
        show(isDirty: false, canSave: false, isSaving: false)
    }

    private static func button(_ glyph: String, _ name: String) -> Button {
        ComposerParts.iconButton(glyph, name: L10n.string(name), size: 13, foreground: WindowsTheme.text, fill: nil, radius: 6)
    }

    private static func title(_ view: WorkspaceFileView) -> String {
        view == .preview ? L10n.string("Preview") : L10n.string("File source", fallback: "Source")
    }

    private static func other(than view: WorkspaceFileView) -> WorkspaceFileView { view == .source ? .preview : .source }

    func show(_ next: File?) {
        guard next != file else { return }
        let path = file?.path
        file = next
        view.visibility = next == nil ? .collapsed : .visible
        guard let next else { return }
        if namesFile, next.path != path { name.child = SidePanelParts.path(next.path) }
        web.visibility = next.page == nil ? .collapsed : .visible
        if let view = next.view, view != chosen { draw(view) }
        for choice in [segments, other] as [WinUI.Control] { choice.isEnabled = next.allowsPreview }
        segments.opacity = next.allowsPreview ? 1 : 0.5
        fit()
    }

    func show(isDirty: Bool, canSave: Bool, isSaving: Bool, away: String? = nil) {
        self.isDirty = isDirty
        for part in [waiting.save, waiting.discard] { part.view.visibility = isDirty ? .visible : .collapsed }
        waiting.save.show(isReady: canSave && away == nil, reason: away)
        waiting.discard.show(isReady: !isSaving && away == nil, reason: away)
        fit()
    }

    private func draw(_ view: WorkspaceFileView) {
        nameOther(than: view)
        segments.content = ChoiceSegments.make(
            named: L10n.string("File view"),
            options: [WorkspaceFileView.preview, .source].map { ($0.rawValue, Self.title($0)) }, selected: view.rawValue
        ) { [weak self] value in
            guard let self, let view = WorkspaceFileView(rawValue: value) else { return }
            self.nameOther(than: view)
            self.choose(view)
        }
    }

    private func nameOther(than view: WorkspaceFileView) {
        chosen = view
        let title = Self.title(Self.other(than: view))
        other.content = title
        try? AutomationProperties.setName(other, title)
    }

    private func fit() {
        let hasViews = file?.view != nil, isNarrow = view.actualWidth < (isDirty ? 460 : 355)
        segments.visibility = hasViews && !isNarrow ? .visible : .collapsed
        other.visibility = hasViews && isNarrow ? .visible : .collapsed
    }
}
