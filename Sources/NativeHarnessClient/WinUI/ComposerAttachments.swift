import Foundation
import UWP
import WinUI

@MainActor
final class ComposerAttachments {
    let plusButton: Button
    let chipRow = ScrollViewer()
    var windowHandle: () -> UInt64 = { 0 }
    var target: () -> (draft: any ComposerDraftEditing, policy: HarnessComposerInputPolicy)? = { nil }
    var offersFolders = true
    let commandSearch: ComposerCommandSearch
    var hasDraft: () -> Bool = { false }
    var onStartCommand: () -> Void = {}
    var removeMention: (WorkspaceFileMatch) -> Void = { _ in }
    var removeComment: (BrowserComment.ID) -> Void = { _ in }
    var captureReplacement: (BrowserComment.ID) -> (URL) -> Void = { _ in { _ in } }
    var removeReviewComments: () -> Void = {}
    var removeReviewComment: (UUID) -> Void = { _ in }
    var connectors: () -> ComposerConnectorList? = { nil }
    var refreshConnectors: (@MainActor () async -> Void)?
    var onConnectorSwitch: (UUID, Bool) -> Void = { _, _ in }
    var onConnectorSignIn: ((UUID) -> Void)?
    var onManageConnectors: ((_ adding: Bool) -> Void)?

    private let chips = StackPanel()
    private let log: QAEventLog
    private var shown: [CodexUserInput]?
    private var shownMentions: [WorkspaceFileMatch] = []
    private var shownComments: [BrowserComment] = []
    private var shownReviewComments: [DiffComment] = []
    private var menuCarriesImages: Bool?
    private var searchesCommands = false
    private var listedConnectors: ComposerConnectorList?

    private static let thumbnailSide: Double = 48
    private static let longestNote = 60
    private static let removeFill = ThemeColor(light: .ink(0.6), dark: .ink(0.6))

    init(log: QAEventLog) {
        self.log = log
        commandSearch = ComposerCommandSearch(log: log)
        plusButton = ComposerParts.iconButton(ComposerParts.Glyph.plus, name: L10n.string("Add files and more"),
                                              foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        try? ToolTipService.setToolTip(plusButton, L10n.string("Add files and more"))
        plusButton.visibility = .collapsed

        chips.orientation = .horizontal
        chips.spacing = 6
        chipRow.horizontalScrollBarVisibility = .hidden
        chipRow.horizontalScrollMode = .enabled
        chipRow.verticalScrollBarVisibility = .disabled
        chipRow.verticalScrollMode = .disabled
        chipRow.content = chips
        chipRow.visibility = .collapsed
    }

    func show(policy: HarnessComposerInputPolicy?) {
        plusButton.visibility = policy?.showsMentionControl == true ? .visible : .collapsed
        guard let policy, policy.carriesImages != menuCarriesImages else { return }
        menuCarriesImages = policy.carriesImages
        if offersFolders {
            try? ToolTipService.setToolTip(plusButton, L10n.string("Add files and more · Type @ to mention a file"))
        }
        let menu = MenuFlyout()
        menu.placement = .topEdgeAlignedLeft
        let fileItem = ComposerParts.menuItem(
            policy.carriesImages ? L10n.string("Add files or photos") : L10n.string("Add files"),
            glyph: ComposerParts.Glyph.attach) { [weak self] in self?.choose(folders: false) }
        menu.items.append(fileItem)
        if offersFolders {
            menu.items.append(ComposerParts.menuItem(L10n.string("Add folder"), glyph: ComposerParts.Glyph.folder) {
                [weak self] in self?.choose(folders: true)
            })
        }
        let commandItem = ComposerParts.menuItem(L10n.string("Slash commands"), glyph: "\u{E756}", keys: "/") { [weak self] in
            self?.startCommand()
        }
        menu.items.append(commandItem)
        let connectorItem = MenuFlyoutSubItem()
        connectorItem.text = L10n.string("Connectors")
        let icon = FontIcon()
        icon.glyph = "\u{E71B}"
        connectorItem.icon = icon
        menu.items.append(connectorItem)
        menu.opening.addHandler { [weak self] _, _ in
            fileItem.isEnabled = self?.target() != nil
            self?.searchesCommands = false
            commandItem.visibility = self?.commandSearch.source() == nil ? .collapsed : .visible
            self?.fillConnectors(connectorItem)
            self?.readConnectorsAgain(connectorItem)
        }
        menu.closed.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.searchCommands() }
        }
        plusButton.flyout = menu
    }

    func leaveCommands() {
        searchesCommands = false
        commandSearch.close()
    }

    private func startCommand() {
        guard hasDraft() else { return onStartCommand() }
        searchesCommands = true
        if plusButton.flyout?.isOpen != true { searchCommands() }
    }

    private func searchCommands() {
        guard searchesCommands, plusButton.flyout?.isOpen != true else { return }
        searchesCommands = false
        commandSearch.open(over: plusButton)
    }

    private func readConnectorsAgain(_ item: MenuFlyoutSubItem) {
        guard let refreshConnectors else { return }
        Task { [weak self] in
            await refreshConnectors()
            guard let self, self.plusButton.flyout?.isOpen == true, self.connectors() != self.listedConnectors else { return }
            self.fillConnectors(item)
        }
    }

    private func fillConnectors(_ item: MenuFlyoutSubItem) {
        item.items.clear()
        listedConnectors = connectors()
        guard let list = listedConnectors else {
            item.visibility = .collapsed
            return
        }
        item.visibility = .visible
        item.text = [L10n.string("Connectors"), list.hint].compactMap { $0 }.joined(separator: " · ")
        if let onManageConnectors {
            item.items.append(ComposerParts.menuItem(L10n.string("Manage connectors")) { onManageConnectors(false) })
            item.items.append(ComposerParts.menuItem(L10n.string("Add connectors")) { onManageConnectors(true) })
        }
        let yardlet = list.yardletRows, notes = list.footnotes(switches: true)
        let session = list.rows.filter { $0.source == .session }
        if !yardlet.isEmpty, item.items.size > 0 { item.items.append(MenuFlyoutSeparator()) }
        let turnedOff = notes.first { $0.displayColumns > Self.longestNote }
        for row in yardlet { item.items.append(connectorRow(row, turnedOff: turnedOff)) }
        if !session.isEmpty {
            if item.items.size > 0 { item.items.append(MenuFlyoutSeparator()) }
            item.items.append(Self.words(L10n.string("The harness's own servers")))
            for row in session { item.items.append(Self.words(row.name, status: row.statusText)) }
        }
        for note in notes where note.displayColumns <= Self.longestNote {
            if item.items.size > 0 { item.items.append(MenuFlyoutSeparator()) }
            item.items.append(Self.words(note))
        }
        log.write("composer connectors: \(list.rows.map { "\(QAEventLog.masked($0.name)) \($0.state)" }.joined(separator: ", "))")
    }

    private static func words(_ title: String, status: String? = nil) -> MenuFlyoutItem {
        let line = MenuFlyoutItem()
        line.text = title
        if let status { line.keyboardAcceleratorTextOverride = status }
        line.isEnabled = false
        return line
    }

    private func connectorRow(_ row: ComposerConnectorList.Row, turnedOff: String?) -> MenuFlyoutItemBase {
        if row.canReconnect, let id = row.connectorID, let onConnectorSignIn {
            let line = ComposerParts.menuItem(row.name, keys: row.reconnectTitle) { onConnectorSignIn(id) }
            line.icon = ConnectorIcon.menuIcon(row.icons, dark: chipRow.actualTheme == .dark)
            return line
        }
        guard row.isSwitchable, let id = row.connectorID else {
            let line = Self.words(row.name, status: row.statusText)
            line.icon = ConnectorIcon.menuIcon(row.icons, dark: chipRow.actualTheme == .dark)
            return line
        }
        let toggle = ToggleMenuFlyoutItem()
        toggle.text = row.name
        toggle.icon = ConnectorIcon.menuIcon(row.icons, dark: chipRow.actualTheme == .dark)
        toggle.isChecked = row.isOn
        toggle.keyboardAcceleratorTextOverride = row.statusText
        try? AutomationProperties.setName(toggle, row.name)
        if row.state == .offInTask, let turnedOff {
            try? ToolTipService.setToolTip(toggle, turnedOff)
            try? AutomationProperties.setHelpText(toggle, turnedOff)
        }
        toggle.click.addHandler { [weak self] sender, _ in
            guard let toggle = sender as? ToggleMenuFlyoutItem else { return }
            self?.onConnectorSwitch(id, toggle.isChecked)
        }
        return toggle
    }

    func redraw(_ attachments: [CodexUserInput], mentions: [WorkspaceFileMatch] = [], comments: [BrowserComment] = [],
                reviewComments: [DiffComment] = []) {
        guard attachments != shown || mentions != shownMentions || comments != shownComments
            || reviewComments != shownReviewComments else { return }
        shown = attachments
        shownMentions = mentions
        shownComments = comments
        shownReviewComments = reviewComments
        chips.children.clear()
        for match in mentions {
            chips.children.append(chip(.mention(name: match.name, path: match.url)) { [weak self] in
                self?.removeMention(match)
            })
        }
        for (index, input) in attachments.enumerated() {
            chips.children.append(chip(input) { [weak self] in self?.remove(at: index) })
        }
        for comment in comments {
            chips.children.append(chip(comment) { [weak self] in self?.removeComment(comment.id) })
        }
        if !reviewComments.isEmpty { chips.children.append(chip(reviewComments)) }
        chipRow.visibility = chips.children.size == 0 ? .collapsed : .visible
    }

    func paste(_ args: TextControlPasteEventArgs?) {
        guard let attach = receiver("pasted"),
              let clipboard = WindowsClipboard.attachment(window: windowHandle()) else { return }
        args?.handled = true
        attach(clipboard)
    }

    func takeDrops(on card: ComposerCard) {
        card.drop.receiver = { [weak self] in self?.receiver("dropped") }
    }

    private func receiver(_ how: String) -> ComposerDrop.Receiver? {
        guard let (draft, policy) = target(), policy.showsMentionControl else { return nil }
        return { [log] input in
            if case let .files(urls) = input {
                Task {
                    let folders = await ComposerAttachmentIntake.directories(among: urls)
                    draft.attachFiles(urls, policy: policy, isDirectory: folders.contains)
                    log.write("\(how) files: \(QAEventLog.masked(urls.map(\.lastPathComponent).joined(separator: ", ")))")
                }
            } else if case let .unsaved(names) = input {
                draft.notice = WindowsClipboard.unsavedNotice(names)
                log.write("\(how) files: \(names.count) without a place on disk")
            } else if let png = input.png {
                let attaching = draft.attachPastedImage(policy: policy, png: png)
                Task {
                    await attaching?.value
                    log.write("\(how) image: \(draft.attachments.count) attached")
                }
            }
        }
    }

    private func choose(folders: Bool) {
        guard let target = target() else { return }
        let window = windowHandle(), title = folders ? L10n.string("Add folder") : L10n.string("Add files")
        Task { [log] in
            guard let urls = await WindowsFolderPicker.chooseItems(window: window, title: title, folders: folders) else { return }
            target.draft.add(chosen: folders ? ComposerAttachmentIntake.chosenFolders(urls)
                : ComposerAttachmentIntake.chosenInputs(urls, policy: target.policy))
            let names = QAEventLog.masked(urls.map(\.lastPathComponent).joined(separator: ", "))
            log.write("added \(folders ? "folders" : "files"): \(names)")
        }
    }

    private func remove(at index: Int) {
        guard let target = target() else { return }
        target.draft.removeAttachment(at: index)
    }

    private func chip(_ comments: [DiffComment]) -> FrameworkElement {
        let title = DiffComment.countTitle(comments.count)
        let chip = Self.labelChip(title, glyph: "\u{E90A}", removing: L10n.string("Remove comments attachment")) { [weak self] in
            self?.removeReviewComments()
        }
        try? AutomationProperties.setName(chip, title)
        try? ToolTipService.setToolTip(chip, DiffComment.help(comments))
        guard comments.count > 1 else { return chip }
        let choose = ConversationStyle.plainButton(ConversationStyle.icon("\u{E70D}", size: 8), name: L10n.string("Remove…")) {}
        choose.minWidth = 16
        choose.verticalAlignment = .center
        choose.flyout = removalMenu(comments)
        if let row = chip.child as? StackPanel { row.children.insertAt(2, choose) }
        return chip
    }

    private func removalMenu(_ comments: [DiffComment]) -> MenuFlyout {
        let menu = MenuFlyout()
        for comment in comments {
            let id = comment.id, words = comment.summary(limit: 60)
            menu.items.append(TaskActions.item(L10n.format("Remove %@", words)) { [weak self] in self?.removeReviewComment(id) })
        }
        return menu
    }

    private func chip(_ comment: BrowserComment, remove: @escaping @MainActor () -> Void) -> FrameworkElement {
        let name = "\(L10n.string("Picked element")): \(comment.chipLabel)"
        guard let image = comment.image else {
            let chip = Self.labelChip(comment.chipLabel, glyph: "\u{E8B0}", remove: remove)
            try? AutomationProperties.setName(chip, name)
            try? ToolTipService.setToolTip(chip, comment.chipHelp)
            return chip
        }
        let words = ComposerParts.label(comment.chipLabel, size: 11, weight: 400)
        WholeWords.wrap(words, lines: 2)
        words.maxWidth = 160
        words.verticalAlignment = .center
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 6
        row.children.append(Self.thumbnail(image, name: comment.target, markUp: { [weak self] root in
            guard let replace = self?.captureReplacement(comment.id) else { return }
            ImageMarkupDialog.open(image, over: root) { self?.took($0, replace) }
        }, remove: remove))
        row.children.append(words)
        try? AutomationProperties.setName(row, name)
        try? ToolTipService.setToolTip(row, comment.chipHelp)
        return row
    }

    private func chip(_ input: CodexUserInput, remove: @escaping @MainActor () -> Void) -> FrameworkElement {
        let name = input.chipLabel
        if case let .localImage(url, _) = input, url.isFileURL {
            return Self.thumbnail(url, name: name, markUp: { [weak self] root in
                let draft = self?.target()?.draft
                ImageMarkupDialog.open(url, over: root) {
                    self?.took($0) { copy in
                        guard let draft, let index = draft.attachments.firstIndex(of: input) else { return }
                        draft.replaceAttachment(at: index, withMarkedUp: copy)
                    }
                }
            }, remove: remove)
        }
        if case let .image(url, _) = input, url.isFileURL || url.scheme == "data" || url.scheme == TranscriptMemoryImages.scheme {
            return Self.thumbnail(url, name: name, remove: remove)
        }
        let chip = Self.labelChip(name, glyph: Self.glyph(for: input), remove: remove)
        try? AutomationProperties.setName(chip, "\(L10n.string("Attached input")): \(name)")
        try? ToolTipService.setToolTip(chip, name)
        return chip
    }

    private func took(_ copy: URL?, _ use: (URL) -> Void) {
        if let copy { use(copy) } else { target()?.draft.notice = L10n.string("The image could not be opened.") }
    }

    static func labelChip(_ name: String, glyph: String, tint: ThemeColor = WindowsTheme.secondaryText, isBusy: Bool = false,
                          removing: String = L10n.string("Remove attachment"),
                          remove: @escaping @MainActor () -> Void) -> Border {
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 4
        row.children.append(isBusy ? ConversationStyle.spinner(size: 10) as UIElement
            : ComposerParts.glyph(glyph, size: 10, color: tint) as UIElement)
        let words = MiddleLabel(name, size: 11, weight: 400).view
        words.maxWidth = 220
        row.children.append(words)
        row.children.append(removeButton(size: 16, name: removing, of: name, action: remove))
        let chip = Border()
        SidebarStyle.least(24, of: chip)
        chip.padding = Thickness(left: 7, top: 0, right: 3, bottom: 0)
        chip.cornerRadius = ComposerParts.corners(12)
        chip.background = WindowsTheme.subtleFill.brush
        chip.child = row
        return chip
    }

    static func thumbnail(_ url: URL, name: String, markUp: (@MainActor (XamlRoot) -> Void)? = nil,
                          remove: @escaping @MainActor () -> Void) -> Grid {
        let side = thumbnailSide, tile = Grid()
        let shown = ConversationPicture(key: url.absoluteString, name: name, source: .url(url))
        let showLabel: @MainActor () -> Void = {
            for _ in 0..<min(2, tile.children.size) { tile.children.removeAt(0) }
            tile.width = .nan
            tile.height = .nan
            let chip = labelChip(name, glyph: ComposerParts.Glyph.image, remove: remove)
            chip.verticalAlignment = .center
            try? ToolTipService.setToolTip(chip, name)
            tile.children.insertAt(0, chip)
        }
        try? AutomationProperties.setName(tile, "\(L10n.string("Attached input")): \(name)")
        guard let bitmap = ConversationImages.bitmap(for: shown, width: Int32(side * 2), height: Int32(side * 2),
                                                     failed: showLabel) else {
            showLabel()
            return tile
        }
        let image = Image()
        image.source = bitmap
        image.stretch = .uniformToFill
        let frame = Border()
        frame.width = side
        frame.height = side
        frame.cornerRadius = ComposerParts.corners(8)
        frame.background = WindowsTheme.subtleFill.brush
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.child = image
        let picture = Button()
        ComposerParts.styleFlat(picture, radius: 8)
        picture.width = side
        picture.height = side
        picture.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        picture.content = frame
        try? AutomationProperties.setName(picture, name)
        try? ToolTipService.setToolTip(picture, L10n.format("%@ · Click to view", name))
        ConversationImages.opensViewer(picture, [shown], at: 0, markUp: markUp)
        tile.width = side
        tile.height = side
        tile.children.append(picture)
        let button = removeButton(size: 16, of: name, color: ComposerParts.white, fill: removeFill, action: remove)
        button.horizontalAlignment = .right
        button.verticalAlignment = .top
        button.margin = Thickness(left: 0, top: 3, right: 3, bottom: 0)
        tile.children.append(button)
        return tile
    }

    private static func removeButton(size: Double, name: String = L10n.string("Remove attachment"), of attachment: String,
                                     color: ThemeColor = WindowsTheme.secondaryText, fill: ThemeColor? = nil,
                                     action: @escaping @MainActor () -> Void) -> Button {
        let button = ComposerParts.iconButton(ComposerParts.Glyph.remove, name: name,
                                              size: 8, foreground: color, fill: fill,
                                              radius: size / 2)
        button.width = size
        button.height = size
        try? AutomationProperties.setHelpText(button, attachment)
        button.click.addHandler { _, _ in PressOnce.act(action) }
        return button
    }

    private static func glyph(for input: CodexUserInput) -> String {
        switch input {
        case .text: "\u{E8E4}"
        case .image, .localImage: ComposerParts.Glyph.image
        case .audio, .localAudio: "\u{E8D6}"
        case .skill: ComposerParts.Glyph.skill
        case let .mention(_, path): path.hasDirectoryPath ? ComposerParts.Glyph.folder : ComposerParts.Glyph.file
        case .unknown: "\u{E897}"
        }
    }
}
