import Foundation
import UWP
import WinUI

@MainActor
final class MailAttachmentPane {
    struct State: Equatable {
        var item: MailAttachmentViewer.Item
        var fetch: MailAttachmentViewer.Fetch?
        var index: Int
        var count: Int
        var saveFailure: String?
    }

    let view = Grid()
    private let viewer: MailAttachmentViewer
    private let windowHandle: @MainActor () -> UInt64
    private let name = ComposerParts.label("", size: 14, color: WindowsTheme.text, weight: 600)
    private let size = ComposerParts.label("", size: 12.5, weight: 400)
    private let place = ComposerParts.label("", size: 12.5, weight: 400)
    private let problem = ConnectorSetupParts.problem()
    private let slot = Border()
    private let previous: Button
    private let next: Button
    private let close: Button
    private let openElsewhere: Button
    private let save: Button
    private var shown: State?
    private var drawnFetch: (item: MailAttachmentViewer.Item, fetch: MailAttachmentViewer.Fetch?)?

    init(viewer: MailAttachmentViewer, windowHandle: @escaping @MainActor () -> UInt64) {
        self.viewer = viewer
        self.windowHandle = windowHandle
        previous = MailParts.iconButton(ConversationStyle.Glyph.chevronLeft, name: L10n.string("Previous file")) { viewer.showPrevious() }
        next = MailParts.iconButton(ConversationStyle.Glyph.chevronRight, name: L10n.string("Next file")) { viewer.showNext() }
        close = MailParts.iconButton(ConversationStyle.Glyph.cancel, name: L10n.string("Close")) { viewer.close() }
        openElsewhere = ConversationStyle.grayButton(L10n.string("Open in Another App")) {}
        save = ConversationStyle.prominentButton(L10n.string("Save…")) {}
        layOut()
    }

    func show(_ state: State) {
        guard state != shown else { return }
        shown = state
        name.text = state.item.file.name
        size.text = MailAttachmentFiles.sizeText(state.item.file)
        place.text = state.count > 1 ? "\(state.index + 1) / \(state.count)" : ""
        ConnectorSetupParts.show(place, when: state.count > 1)
        for (button, isShown) in [(previous, state.count > 1), (next, state.count > 1)] {
            ConnectorSetupParts.show(button, when: isShown)
        }
        previous.isEnabled = state.index > 0
        next.isEnabled = state.index + 1 < state.count
        var ready: URL?
        if case let .ready(url)? = state.fetch { ready = url }
        ConnectorSetupParts.show(openElsewhere, when: ready != nil)
        if let ready {
            let title = MailAttachmentSaving.openTitle(ready)
            openElsewhere.content = title
            try? AutomationProperties.setName(openElsewhere, title)
        }
        ConnectorSetupParts.show(save, when: !MailAttachmentFiles.isTooLarge(state.item.file))
        ConnectorSetupParts.show(state.saveFailure, in: problem)
        if drawnFetch?.item != state.item || drawnFetch?.fetch != state.fetch { showContent(state) }
    }

    func takeKeyboard() {
        WindowKeyboard.give(to: close)
    }

    private func layOut() {
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        let title = ConnectorSetupParts.line(spacing: 10, [close, name, size])
        let actions = ConnectorSetupParts.line(spacing: 8, [place, openElsewhere, save])
        actions.verticalAlignment = .center
        let header = Grid()
        header.padding = Thickness(left: 14, top: 10, right: 16, bottom: 10)
        header.columnSpacing = 12
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        header.children.append(title)
        try? Grid.setColumn(actions, 1)
        header.children.append(actions)
        view.children.append(header)
        problem.margin = Thickness(left: 16, top: 0, right: 16, bottom: 6)
        try? Grid.setRow(problem, 1)
        view.children.append(problem)
        let body = Grid()
        body.columnSpacing = 14
        body.padding = Thickness(left: 12, top: 0, right: 12, bottom: 20)
        SidebarStyle.columns(body, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        for (column, part) in [previous, slot, next].enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            body.children.append(part)
        }
        slot.verticalAlignment = .stretch
        try? Grid.setRow(body, 2)
        view.children.append(body)
        openElsewhere.click.addHandler { [weak self] _, _ in self?.openOutside() }
        save.click.addHandler { [weak self] _, _ in self?.saveShown() }
        view.loaded.addHandler { [weak self] _, _ in self?.takeKeyboard() }
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            switch args.key {
            case .escape: self.viewer.close()
            default:
                switch TaskKeys.command(args.key, in: .images) {
                case .imagePrevious?: self.viewer.showPrevious()
                case .imageNext?: self.viewer.showNext()
                default: return
                }
            }
            args.handled = true
        }
    }

    private func showContent(_ state: State) {
        let hadKeyboard = KeptKeyboard(in: slot) != nil
        defer { if hadKeyboard { takeKeyboard() } }
        drawnFetch = (state.item, state.fetch)
        let item = state.item, words = MailAttachmentFiles.sizeText(item.file)
        let name = MailAttachmentDownload.safeName(item.file.name)
        switch state.fetch {
        case .ready(let url)?:
            let unavailable: @MainActor () -> UIElement = { [weak self] in
                self?.notice(item.file.name, L10n.string("This kind of file can't be shown here."),
                             action: (MailAttachmentSaving.openTitle(url), { self?.openOutside() })) ?? Border()
            }
            let home = FilePreviews.Home.here(open: { MailAttachmentSaving.open($0) })
            slot.child = switch WorkspaceFileMedia(url).map(\.kind) {
            case .image?: FilePreviews.image(url, name: name, home: home, unavailable: unavailable)
            case .pdf?: PDFPages.view(url, name: name, home: home, unavailable: { _ in unavailable() })
            case let kind? where kind == .movie || kind == .audio:
                FilePreviews.film(url, name: name, isSound: kind == .audio, unavailable: unavailable)
            default: unavailable()
            }
        case .asking?:
            slot.child = notice(item.file.name, MailAttachmentFiles.askingWords(item.file, oversize: viewer.isOversize(item)),
                                action: (L10n.string("Download"), { [viewer] in viewer.read(item, confirmed: true) }))
        case .reading(let share)?:
            var parts: [FrameworkElement] = [ComposerParts.glyph(MailParts.Glyph.attachment, size: 34),
                                             ConversationStyle.spinner(size: 16)]
            let amount = share.map { "\(Int($0 * 100))% · \(words)" } ?? words
            parts.append(ComposerParts.label(amount, size: 12.5, weight: 400))
            parts.append(ConversationStyle.grayButton(L10n.string("Cancel")) { [viewer] in viewer.cancel(item) })
            let column = ConnectorSetupParts.column(spacing: 12)
            column.horizontalAlignment = .center
            column.verticalAlignment = .center
            for part in parts {
                part.horizontalAlignment = .center
                column.children.append(part)
            }
            slot.child = column
        case .failed(let reason)?:
            slot.child = notice(L10n.string("This file could not be downloaded"), reason,
                                action: (L10n.string("Try again"), { [viewer] in viewer.read(item, confirmed: true) }))
        case .tooLarge?:
            slot.child = notice(item.file.name, L10n.format(
                "This file is %@, larger than Yardlet opens. Open the message on the service's website to get it.", words), action: nil)
        case nil:
            let ring = ConversationStyle.spinner(size: 16)
            ring.horizontalAlignment = .center
            ring.verticalAlignment = .center
            slot.child = ring
        }
    }

    private func notice(_ title: String, _ detail: String, action: (String, @MainActor () -> Void)?) -> UIElement {
        MailParts.emptyPage(glyph: MailParts.Glyph.attachment, title: title, detail: detail,
                            action: action.map { ConversationStyle.prominentButton($0.0, action: $0.1) })
    }

    private func openOutside() {
        guard let item = shown?.item, let url = viewer.url(of: item) else { return }
        MailAttachmentSaving.open(url)
    }

    private func saveShown() {
        guard let item = shown?.item else { return }
        MailAttachmentSaving.save(item, viewer: viewer, windowHandle: windowHandle)
    }
}

@MainActor
enum MailAttachmentSaving {
    nonisolated static func openTitle(_ url: URL, runs: (URL) -> Bool = WindowsFileExplorer.runs) -> String {
        L10n.string(runs(url) ? "Show in File Explorer" : "Open in Another App")
    }

    static func open(_ url: URL) { WindowsFileExplorer.openOrReveal(url) }

    static func save(_ item: MailAttachmentViewer.Item, viewer: MailAttachmentViewer, windowHandle: @escaping @MainActor () -> UInt64) {
        Task {
            guard let place = await WindowsFolderPicker.chooseSavePlace(window: windowHandle(), title: L10n.string("Save"),
                                                                        name: MailAttachmentDownload.safeName(item.file.name))
            else { return }
            _ = await viewer.save(item, to: place)
        }
    }

    static func saveAll(_ items: [MailAttachmentViewer.Item], viewer: MailAttachmentViewer,
                        windowHandle: @escaping @MainActor () -> UInt64) {
        Task {
            guard let folder = await WindowsFolderPicker.chooseFolder(window: windowHandle(), title: L10n.string("Save All…"))
            else { return }
            _ = await viewer.saveAll(items, to: folder)
        }
    }
}
