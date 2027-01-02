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
        var enclosed: MailEnclosedReading.Phase?
        var opensEnclosed = false

        @MainActor
        init?(_ viewer: MailAttachmentViewer) {
            guard let item = viewer.shown, let position = viewer.position else { return nil }
            self.item = item
            fetch = viewer.fetch(of: item)
            index = position.index
            count = position.count
            saveFailure = viewer.saveFailure
            enclosed = viewer.enclosed?.phase
            opensEnclosed = viewer.opensEnclosed
        }
    }

    let view = Grid()
    let viewer: MailAttachmentViewer
    private let doors: MailEnclosedPage.Doors
    private let name = ComposerParts.label("", size: 14, color: WindowsTheme.text, weight: 600)
    private let size = ComposerParts.label("", size: 12.5, weight: 400)
    private let place = ComposerParts.label("", size: 12.5, weight: 400)
    private let problem = ConnectorSetupParts.problem()
    private let slot = Border()
    private let header = Grid()
    private let actions: StackPanel
    private let previous: Button
    private let next: Button
    private let close: Button
    private let openElsewhere: Button
    private let mainSave: Button
    private let quietSave: Button
    private var savesProminently = true
    private var drawsPreview: Bool?
    private var shown: State?
    private var drawnState: State?
    private var progress: (item: MailAttachmentViewer.Item, words: TextBlock)?
    private var layout = MailFileHeader.beside
    private let content = FileContentPreview()
    private var enclosed: MailEnclosedPage?
    private var opening: Task<Void, Never>?
    private var showsFilm = false
    private var isFocusInside = false
    private var wantsKeyboard = false

    init(viewer: MailAttachmentViewer, doors: MailEnclosedPage.Doors) {
        self.viewer = viewer
        self.doors = doors
        previous = Self.tool(ConversationStyle.Glyph.chevronLeft, L10n.string("Previous file")) { viewer.showPrevious() }
        next = Self.tool(ConversationStyle.Glyph.chevronRight, L10n.string("Next file")) { viewer.showNext() }
        close = Self.tool(ConversationStyle.Glyph.cancel, L10n.string("Close")) { viewer.close() }
        openElsewhere = Self.button(L10n.string("Open in Another App")) {}
        mainSave = Self.button(L10n.string("Save…"), isMain: true) {}
        quietSave = Self.button(L10n.string("Save…")) {}
        quietSave.visibility = .collapsed
        actions = ConnectorSetupParts.line(spacing: MailFileHeader.spacing, [openElsewhere, quietSave, mainSave])
        layOut()
        listen()
    }

    private var save: Button { savesProminently ? mainSave : quietSave }
    var item: MailAttachmentViewer.Item? { shown?.item }
    var hasKeyboard: Bool { held != nil || isFocusInside }

    func show(_ state: State) {
        guard state != shown else { return }
        let before = shown, held = held
        shown = state
        name.text = state.item.file.name
        try? ToolTipService.setToolTip(name, state.item.file.name)
        size.text = MailAttachmentFiles.sizeText(state.item.file)
        place.text = state.count > 1 ? "\(state.index + 1) / \(state.count)" : ""
        ConnectorSetupParts.show(place, when: state.count > 1)
        for button in [previous, next] { ConnectorSetupParts.show(button, when: state.count > 1) }
        previous.isEnabled = state.index > 0
        next.isEnabled = state.index + 1 < state.count
        let isNew = drawnState.map { $0.item != state.item || $0.fetch != state.fetch || $0.enclosed != state.enclosed
            || $0.opensEnclosed != state.opensEnclosed } ?? true
        if isNew { drawsPreview = nil }
        showActions(state)
        if before?.saveFailure != state.saveFailure { showFailure(state.saveFailure) }
        let isReplaced = isNew && showContent(state)
        if let held { keep(held, isReplaced: isReplaced) }
        arrange()
        if before != nil, before?.item != state.item { say() }
    }

    func takeKeyboard() {
        try? view.updateLayout()
        wantsKeyboard = !WindowKeyboard.give(.programmatic, to: close)
        say()
    }

    func takeKeyboard(at item: MailAttachmentViewer.Item) {
        if let enclosed { enclosed.takeKeyboard(at: item) } else { takeKeyboard() }
    }

    func leave() {
        opening?.cancel()
        opening = nil
        enclosed?.close()
        enclosed = nil
    }

    private func say() {
        guard let shown, ScreenReader.isInFront(name) else { return }
        ScreenReader.say([shown.item.file.name, place.text].filter { !$0.isEmpty }.joined(separator: ", "), from: name)
    }

    private func showActions(_ state: State) {
        var ready: URL?
        if case let .ready(url)? = state.fetch { ready = url }
        let stage = ready != nil && drawsPreview == false ? MailAttachmentStage.unsupported
            : MailAttachmentStage(state.fetch, mimeType: state.item.file.mimeType, drawsPreview: drawsPreview,
                                  readsMessages: state.opensEnclosed)
        let header = MailAttachmentHeader(stage, isNewDesign: MailLook.current.isDesign)
        ConnectorSetupParts.show(openElsewhere, when: header.opensElsewhere)
        if let ready {
            let title = MailAttachmentSaving.openTitle(ready)
            if MailLook.current.isDesign {
                openElsewhere.content = DesignParts.words(title)
            } else {
                openElsewhere.content = title
            }
            try? AutomationProperties.setName(openElsewhere, title)
        }
        savesProminently = header.savesProminently
        let canSave = !MailAttachmentFiles.isTooLarge(state.item.file)
        ConnectorSetupParts.show(mainSave, when: canSave && savesProminently)
        ConnectorSetupParts.show(quietSave, when: canSave && !savesProminently)
    }

    private func cannotShow() {
        guard drawsPreview != false, let shown else { return }
        let held = held
        drawsPreview = false
        showActions(shown)
        if let held { keep(held, isReplaced: false) }
        arrange()
    }

    private func showFailure(_ words: String?) {
        guard let words, view.isLoaded else { return ConnectorSetupParts.show(words, in: problem) }
        ConnectorSetupParts.tell(words, in: problem)
    }

    private var controls: [(place: MailFileKeyboard, control: Button)] {
        [(.close, close), (.previous, previous), (.next, next), (.open, openElsewhere), (.save, save)]
    }

    private var held: (place: MailFileKeyboard, state: FocusState)? {
        if let found = controls.first(where: { $0.control.focusState != .unfocused }) {
            return (found.place, found.control.focusState)
        }
        return KeptKeyboard(in: slot) == nil ? nil : (.content, .programmatic)
    }

    private func keep(_ held: (place: MailFileKeyboard, state: FocusState), isReplaced: Bool) {
        var usable = Set(controls.filter { $0.control.isEnabled && $0.control.visibility == .visible }.map(\.place))
        if !isReplaced { usable.insert(.content) }
        let next = MailFileKeyboard.place(after: held.place, usable: usable)
        guard let control = controls.first(where: { $0.place == next })?.control, control.focusState == .unfocused else { return }
        try? control.updateLayout()
        WindowKeyboard.give(held.state, to: control)
    }

    private func layOut() {
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star])
        let title = Grid()
        title.columnSpacing = 10
        SidebarStyle.columns(title, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        for (column, part) in ([close, name, size, place] as [FrameworkElement]).enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            title.children.append(part)
        }
        name.horizontalAlignment = .left
        actions.verticalAlignment = .center
        actions.horizontalAlignment = .right
        header.padding = Thickness(left: 14, top: 10, right: 16, bottom: 10)
        header.columnSpacing = 12
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        MailParts.rows(header, [SidebarStyle.auto, SidebarStyle.auto])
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
        for (column, part) in ([previous, slot, next] as [FrameworkElement]).enumerated() {
            part.verticalAlignment = .center
            try? Grid.setColumn(part, Int32(column))
            body.children.append(part)
        }
        slot.verticalAlignment = .stretch
        try? Grid.setRow(body, 2)
        view.children.append(body)
    }

    private func listen() {
        openElsewhere.click.addHandler { [weak self] _, _ in self?.openOutside() }
        for save in [mainSave, quietSave] { save.click.addHandler { [weak self] _, _ in self?.saveShown() } }
        header.sizeChanged.addHandler { [weak self] _, _ in self?.arrange() }
        actions.sizeChanged.addHandler { [weak self] _, _ in self?.arrange() }
        view.gotFocus.addHandler { [weak self] _, _ in self?.isFocusInside = true }
        view.lostFocus.addHandler { [weak self] _, _ in self?.isFocusInside = false }
        view.loaded.addHandler { [weak self] _, _ in
            guard let self, self.wantsKeyboard else { return }
            self.wantsKeyboard = false
            WindowKeyboard.give(.programmatic, to: self.close)
        }
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, let step = self.step(args.key) else { return }
            args.handled = true
            switch step {
            case .close: self.viewer.close()
            case .previous: self.viewer.showPrevious()
            case .next: self.viewer.showNext()
            }
        }
    }

    private func step(_ key: UWP.VirtualKey) -> MailFileStep? {
        let isOnButton = controls.contains { $0.control.focusState != .unfocused }
        return MailFileStep.of(TaskKeys.command(key, in: .images), isEscape: key == .escape, count: shown?.count ?? 0,
                               isInFilm: showsFilm && !isOnButton)
    }

    private func arrange() {
        let width = header.actualWidth - 30
        guard width > 0 else { return }
        func wanted(_ part: FrameworkElement) -> Double {
            guard part.visibility == .visible else { return 0 }
            try? part.measure(.init(width: .infinity, height: .infinity))
            return Double(part.desiredSize.width)
        }
        let title = wanted(close) + wanted(size) + wanted(place) + 42
        let next = MailFileHeader.layout(in: width, title: title, buttons: [openElsewhere, save].map(wanted))
        guard next != layout else { return }
        layout = next
        actions.orientation = next == .stacked ? .vertical : .horizontal
        actions.margin = Thickness(left: 0, top: next == .beside ? 0 : 8, right: 0, bottom: 0)
        try? Grid.setRow(actions, next == .beside ? 0 : 1)
        try? Grid.setColumn(actions, next == .beside ? 1 : 0)
        try? Grid.setColumnSpan(actions, next == .beside ? 1 : 2)
    }

    private func showContent(_ state: State) -> Bool {
        drawnState = state
        let item = state.item, words = MailAttachmentFiles.sizeText(item.file)
        let name = MailAttachmentDownload.safeName(item.file.name)
        if case let .reading(share)? = state.fetch, let progress, progress.item == item {
            progress.words.text = Self.amount(share, of: words)
            return false
        }
        progress = nil
        showsFilm = false
        leave()
        content.clear()
        switch state.fetch {
        case .ready(let url)? where state.opensEnclosed && MailHTMLDocument.isMessage(url, mimeType: item.file.mimeType):
            slot.child = enclosedPage(url, state.enclosed)
        case .ready(let url)?:
            let unavailable: @MainActor () -> UIElement = { [weak self] in
                guard let self else { return Border() }
                if self.shown?.item == item { self.cannotShow() }
                return self.notice(item.file.name, L10n.string("This kind of file can't be shown here."),
                                   action: (MailAttachmentSaving.openTitle(url), { [weak self] in self?.openOutside() }))
            }
            let home = FilePreviews.Home.here(open: { MailAttachmentSaving.open($0) })
            let kind = WorkspaceFileMedia(url)?.kind
            showsFilm = kind == .movie || kind == .audio
            slot.child = switch kind {
            case .image?: FilePreviews.image(url, name: name, home: home, unavailable: unavailable)
            case .pdf?: PDFPages.view(url, name: name, home: home, unavailable: { _ in unavailable() })
            case let kind? where kind == .movie || kind == .audio:
                FilePreviews.film(url, name: name, isSound: kind == .audio, unavailable: unavailable)
            case nil where MailLook.current.isDesign && MailHTMLDocument.isMessage(url, mimeType: item.file.mimeType):
                unavailable()
            default: reading(url, unavailable: unavailable)
            }
        case .asking?:
            slot.child = notice(item.file.name, MailAttachmentFiles.askingWords(item.file, oversize: viewer.isOversize(item)),
                                action: (L10n.string("Download"), { [viewer] in viewer.read(item, confirmed: true) }))
        case .reading(let share)?:
            let amount = ComposerParts.label(Self.amount(share, of: words), size: 12.5, weight: 400)
            progress = (item, amount)
            slot.child = reading(item, amount)
        case .failed(let reason)?:
            slot.child = notice(L10n.string("This file could not be downloaded"), reason,
                                action: (L10n.string("Try again"), { [viewer] in viewer.read(item, confirmed: true) }))
        case .tooLarge?:
            slot.child = notice(item.file.name, L10n.format(
                "This file is %@, larger than Yardlet opens. Open the message on the service's website to get it.", words), action: nil)
        case nil:
            slot.child = Self.ring()
        }
        return true
    }

    private func enclosedPage(_ url: URL, _ phase: MailEnclosedReading.Phase?) -> UIElement {
        guard case let .message(message)? = phase, let files = viewer.enclosed?.viewer else {
            if phase == nil { Task { [viewer] in await viewer.readEnclosed(url) } }
            return FilePreviews.loading()
        }
        var doors = doors
        let takeKey = doors.takeKey
        doors.takeKey = { [weak self] chord, isHeld in
            guard chord == WindowsKeyChord(WindowsKeyChord.escape) else { return takeKey(chord, isHeld) }
            if !isHeld { self?.viewer.close() }
            return true
        }
        let page = MailEnclosedPage(message, files: files, doors: doors)
        enclosed = page
        return page.view
    }

    private func reading(_ url: URL, unavailable: @escaping @MainActor () -> UIElement) -> UIElement {
        opening = Task { [weak self, content] in
            var links = ConversationLinks()
            links.opensOnlyPages = true
            let page = await content.words(of: url, links: links)
            guard !Task.isCancelled, let self else { return }
            let held = self.held
            self.slot.child = page ?? unavailable()
            if let held { self.keep(held, isReplaced: true) }
        }
        return FilePreviews.loading()
    }

    private static func amount(_ share: Double?, of words: String) -> String {
        share.map { "\(Int($0 * 100))% · \(words)" } ?? words
    }

    private static func tool(_ glyph: String, _ name: String, action: @escaping @MainActor () -> Void) -> Button {
        MailLook.current.isDesign ? DesignParts.iconButton(glyph, name: name, action: action)
            : MailParts.iconButton(glyph, name: name, action: action)
    }

    private static func button(_ title: String, isMain: Bool = false, action: @escaping @MainActor () -> Void) -> Button {
        guard !MailLook.current.isDesign else { return DesignParts.button(title, as: isMain ? .primary : .plain, action: action) }
        return isMain ? ConversationStyle.prominentButton(title, action: action)
            : ConversationStyle.grayButton(title, action: action)
    }

    private static func ring() -> ProgressRing {
        let ring = ConversationStyle.spinner(size: 16)
        ring.horizontalAlignment = .center
        try? AutomationProperties.setName(ring, L10n.string("Downloading"))
        return ring
    }

    private func reading(_ item: MailAttachmentViewer.Item, _ amount: TextBlock) -> StackPanel {
        let cancel = Self.button(L10n.string("Cancel")) { [viewer] in viewer.cancel(item) }
        let parts: [FrameworkElement] = [ComposerParts.glyph(MailParts.Glyph.attachment, size: 34), Self.ring(), amount, cancel]
        for part in parts { part.horizontalAlignment = .center }
        let column = ConnectorSetupParts.column(spacing: 12, parts)
        column.horizontalAlignment = .center
        column.verticalAlignment = .center
        return column
    }

    private func notice(_ title: String, _ detail: String, action: (String, @MainActor () -> Void)?) -> UIElement {
        MailParts.emptyPage(glyph: MailParts.Glyph.attachment, title: title, detail: detail,
                            action: action.map { Self.button($0.0, isMain: true, action: $0.1) })
    }

    private func openOutside() {
        guard let item = shown?.item, let url = viewer.url(of: item) else { return }
        MailAttachmentSaving.open(url)
    }

    private func saveShown() {
        guard let item = shown?.item else { return }
        MailAttachmentSaving.save(item, viewer: viewer, windowHandle: doors.windowHandle)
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
            _ = await viewer.save(item) {
                await WindowsFolderPicker.chooseSavePlace(window: windowHandle(), title: L10n.string("Save"),
                                                          name: MailAttachmentDownload.safeName(item.file.name))
            }
        }
    }

    static func saveAll(_ items: [MailAttachmentViewer.Item], viewer: MailAttachmentViewer,
                        windowHandle: @escaping @MainActor () -> UInt64) {
        let title = L10n.format("Choose a folder for %lld files.", Int64(items.count))
        Task {
            _ = await viewer.saveAll(items) { await WindowsFolderPicker.chooseFolder(window: windowHandle(), title: title) }
        }
    }
}
