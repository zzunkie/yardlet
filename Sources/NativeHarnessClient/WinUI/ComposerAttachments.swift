import Foundation
import UWP
import WinUI

@MainActor
final class ComposerAttachments {
    let plusButton: Button
    let chipRow = ScrollViewer()
    var windowHandle: () -> UInt64 = { 0 }
    var target: () -> (draft: any ComposerDraftEditing, policy: HarnessComposerInputPolicy)? = { nil }
    var refusal: () -> (draft: any ComposerDraftEditing, words: String)? = { nil }
    var offersFolders = true
    let commandSearch: ComposerCommandSearch
    var hasDraft: () -> Bool = { false }
    var onStartCommand: () -> Void = {}
    var removeMention: (WorkspaceFileMatch) -> Void = { _ in }
    var removeComment: (BrowserComment.ID) -> Void = { _ in }
    var captureReplacement: (BrowserComment.ID) -> (URL) -> Void = { _ in { _ in } }
    var reviewCommentRemoval: () -> ([DiffComment]) -> Void = { { _ in } }
    var commentsOwner: () -> FrameworkElement? = { nil }
    var removeReviewComment: (UUID) -> Void = { _ in }
    var onLeave: () -> Void = {}
    let connectorList: ComposerConnectorsFlyout

    private let chips = StackPanel()
    private let log: QAEventLog
    private var shown: [CodexUserInput]?
    private var shownMentions: [WorkspaceFileMatch] = []
    private var shownComments: [BrowserComment] = []
    private var shownReviewComments: [DiffComment] = []
    private var shownAttaching = false
    private lazy var attachingSign = LateSign { [weak self] _ in self?.redrawAttaching() }
    private var menuCarriesImages: Bool?
    private var searchesCommands = false
    private var opensConnectors = false

    private static let thumbnailSide: Double = 48
    private static let removeFill = ThemeColor(light: .ink(0.6), dark: .ink(0.6))

    init(log: QAEventLog) {
        self.log = log
        commandSearch = ComposerCommandSearch(log: log)
        connectorList = ComposerConnectorsFlyout(log: log)
        plusButton = ComposerParts.iconButton(ComposerParts.Glyph.plus, name: L10n.string("Add files and more"),
                                              foreground: WindowsTheme.secondaryText, fill: nil,
                                              radius: ComposerLook.shown.controlRadius)
        HoverHint.show(L10n.string("Add files and more"), on: plusButton)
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
            HoverHint.show(L10n.string("Add files and more · Type @ to mention a file"), on: plusButton)
        }
        let menu = DesignMenus.menu(of: .composer)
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
        let line = MenuFlyoutSeparator()
        menu.items.append(line)
        let commandItem = ComposerParts.menuItem(L10n.string("Slash commands"), glyph: "\u{E756}", keys: "/") { [weak self] in
            self?.startCommand()
        }
        menu.items.append(commandItem)
        let connectorItem = ComposerParts.menuItem(L10n.string("Connectors"), glyph: "\u{E71B}") { [weak self] in
            self?.openConnectors()
        }
        menu.items.append(connectorItem)
        menu.opening.addHandler { [weak self] _, _ in
            fileItem.isEnabled = self?.target() != nil
            self?.searchesCommands = false
            commandItem.visibility = self?.commandSearch.source() == nil ? .collapsed : .visible
            self?.opensConnectors = false
            let list = self?.connectorList.source()
            connectorItem.visibility = list == nil ? .collapsed : .visible
            if let list { connectorItem.text = ComposerConnectorsFlyout.title(list) }
            line.visibility = commandItem.visibility == .visible || list != nil ? .visible : .collapsed
        }
        menu.closed.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.openNext() }
        }
        plusButton.flyout = menu
    }

    func leaveCommands() {
        searchesCommands = false
        opensConnectors = false
        commandSearch.close()
        connectorList.close()
    }

    private func openConnectors() {
        opensConnectors = true
        openNext()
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

    private func openNext() {
        guard plusButton.flyout?.isOpen != true else { return }
        searchCommands()
        guard opensConnectors else { return }
        opensConnectors = false
        connectorList.open(over: plusButton)
    }

    func redraw(_ attachments: [CodexUserInput], mentions: [WorkspaceFileMatch] = [], comments: [BrowserComment] = [],
                reviewComments: [DiffComment] = []) {
        let attaching = target()?.draft.attaching, isAttaching = attachingSign.isShown && attaching?.isUnderWay == true
        guard attachments != shown || mentions != shownMentions || comments != shownComments
            || reviewComments != shownReviewComments || isAttaching != shownAttaching else { return }
        shownAttaching = isAttaching
        shown = attachments
        shownMentions = mentions
        shownComments = comments
        shownReviewComments = reviewComments
        let held = HeldChip(in: chips)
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
        if isAttaching, let attaching { chips.children.append(Self.chip(attaching)) }
        chipRow.visibility = chips.children.size == 0 ? .collapsed : .visible
        if let held, !held.returns(to: chips) { onLeave() }
    }

    private func redrawAttaching() {
        redraw(shown ?? [], mentions: shownMentions, comments: shownComments, reviewComments: shownReviewComments)
    }

    private func follow(_ attaching: WorkUnderWay) {
        attachingSign.show(true)
        Task { [attachingSign] in
            await attaching.settled()
            attachingSign.show(attaching.isUnderWay)
        }
    }

    func paste(_ args: TextControlPasteEventArgs?) {
        let attach = receiver("pasted"), refusal = attach == nil ? refusal() : nil
        guard attach != nil || refusal != nil,
              let clipboard = WindowsClipboard.attachment(window: windowHandle()) else { return }
        args?.handled = true
        attach?(clipboard)
        if let refusal { refusal.draft.refuseAttachment(refusal.words) }
    }

    func takeDrops(on card: ComposerCard) {
        card.drop.receiver = { [weak self] in self?.receiver("dropped") }
        card.drop.attaching = { [weak self] in
            guard let attaching = self?.target()?.draft.attaching else { return nil }
            self?.follow(attaching)
            return attaching
        }
    }

    private func receiver(_ how: String) -> ComposerDrop.Receiver? {
        guard let (draft, policy) = target(), policy.showsMentionControl else { return nil }
        let takesFolders = offersFolders
        return { [weak self, log] input in
            defer { if draft.attaching.isUnderWay { self?.follow(draft.attaching) } }
            if case let .files(urls) = input {
                let work = draft.attaching.begin()
                Task {
                    let urls = await WindowsShortcutFiles.followed(urls)
                    let folders = await ComposerAttachmentIntake.directories(among: urls)
                    guard draft.attaching.holds(work) else { return }
                    let isAttached = draft.attachFiles(urls, policy: policy, takesFolders: takesFolders,
                                                       isDirectory: folders.contains)
                    draft.attaching.end(work, succeeded: isAttached)
                    log.write("\(how) files: \(QAEventLog.masked(urls.map(\.lastPathComponent).joined(separator: ", ")))")
                }
            } else if case let .unsaved(names) = input {
                draft.refuseAttachment(WindowsClipboard.unsavedNotice(names))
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
            self?.remove(comments)
        }
        try? AutomationProperties.setName(chip, title)
        HoverHint.show(DiffComment.help(comments), on: chip)
        guard comments.count > 1 else { return chip }
        let choose = ConversationStyle.plainButton(ConversationStyle.icon("\u{E70D}", size: 8), name: L10n.string("Remove…")) {}
        choose.minWidth = 16
        choose.verticalAlignment = .center
        choose.flyout = removalMenu(comments)
        if let row = chip.child as? StackPanel { row.children.insertAt(2, choose) }
        return chip
    }

    private func remove(_ comments: [DiffComment]) {
        let removal = reviewCommentRemoval()
        guard comments.count > 1, let owner = commentsOwner() else { return removal(comments) }
        AgentParts.confirm(L10n.format("Remove %lld comments?", Int64(comments.count)),
                           L10n.string("What you wrote in them is deleted."),
                           action: L10n.string("Remove"), over: owner) { removal(comments) }
    }

    private func removalMenu(_ comments: [DiffComment]) -> MenuFlyout {
        let menu = DesignMenus.menu(of: .composer)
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
            HoverHint.show(comment.chipHelp, on: chip)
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
        HoverHint.show(comment.chipHelp, on: row)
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
        let note = ComposerLook.shown.isDesign && input.goesAsPath ? L10n.string("Sent as a path") : nil
        let chip = Self.labelChip(name, glyph: Self.glyph(for: input), note: note, remove: remove)
        try? AutomationProperties.setName(chip, "\(L10n.string("Attached input")): \(name)")
        try? ToolTipService.setToolTip(chip, name)
        return chip
    }

    private func took(_ copy: URL?, _ use: (URL) -> Void) {
        if let copy { use(copy) } else { target()?.draft.refuseAttachment(L10n.string("The image could not be opened.")) }
    }

    static func chip(_ attaching: WorkUnderWay) -> Border {
        labelChip(L10n.string("Adding attachment…"), glyph: ComposerParts.Glyph.attach, isBusy: true) { attaching.giveUp() }
    }

    static func labelChip(_ name: String, glyph: String, tint: ThemeColor = WindowsTheme.secondaryText, isBusy: Bool = false,
                          note: String? = nil, removing: String = L10n.string("Remove attachment"),
                          remove: @escaping @MainActor () -> Void) -> Border {
        let row = StackPanel()
        row.orientation = .horizontal
        row.spacing = 4
        row.children.append(isBusy ? ConversationStyle.spinner(size: 10) as UIElement
            : ComposerParts.glyph(glyph, size: 10, color: tint) as UIElement)
        let words = MiddleLabel(name, size: 11, weight: 400).view
        words.maxWidth = 220
        row.children.append(words)
        if let note {
            let label = ComposerParts.label("· " + note, size: 11, weight: 400)
            HoverHint.show(L10n.string("The harness gets this file's path and reads the file itself."), on: label)
            row.children.append(label)
        }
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
                                              radius: size / 2, side: size)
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
