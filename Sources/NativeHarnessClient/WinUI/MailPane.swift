import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class MailPane {
    struct Doors {
        var askAgent: @MainActor (MailThread) -> Void
        var openLink: @MainActor (URL) -> Void
        var openConnectors: (@MainActor () -> Void)?
        var googleAccounts: @MainActor () -> [String] = { [] }
        var addGoogleAccounts: @MainActor () -> Void = {}
        var browser: @MainActor () -> TaskWorkspaceState? = { nil }
        var windowHandle: @MainActor () -> UInt64
        var isInFront: @MainActor () -> Bool = { true }
        var openInNewTab: (@MainActor (MailThreadKey) -> Void)?
        var sidebar: SidebarListDoors?
    }

    private enum Content: Equatable {
        case writing(UUID)
        case noAccounts
        case readingAccounts
        case accountsRefused(String)
        case thread(MailThreadPane.State)
        case attachments([MailAttachmentPane.State])
        case selection(MailSelectionPage.State)
        case opening
        case failure(String)
        case nothing
    }

    var view: Grid { frame.view }
    var listView: Grid { list.view }
    let window = MailWindowState()
    private let center: MailboxCenter
    private let doors: Doors
    private let log: QAEventLog
    private let look = MailLook.current
    private let list: any MailListing
    private let columns = Grid()
    private let listColumn = ColumnDefinition()
    private let slot = Border()
    private let stage = Grid()
    private let frame: SidePanelFrame
    private var thread: MailThreadPane?
    private var files: [MailAttachmentPane] = []
    private var selection: MailSelectionPage?
    private var notices: MailNotices?
    private var printing: MailPrintCover?
    private var writing: (id: UUID, pane: MailComposePane)?
    private var browser: (workspace: TaskWorkspaceState, panel: BrowserPanel)?
    private var drawn: Content?
    private var generation = 0
    private var isShown = false
    private var isKeyboardInList = false

    init(center: MailboxCenter, doors: Doors, log: QAEventLog) {
        self.center = center
        self.doors = doors
        self.log = log
        let window = window
        let printing = look.isDesign
            ? MailPrintCover(center: center, window: window, windowHandle: doors.windowHandle, log: log) : nil
        self.printing = printing
        list = MailLists.make(center: center, window: window, doors: .init(
            newMessage: {
                guard let account = center.accountForNewMail(in: window.mailbox) else { return }
                window.write(.new, account: account, center: center)
            },
            googleAccounts: doors.googleAccounts, addGoogleAccounts: doors.addGoogleAccounts,
            openConnectors: doors.openConnectors, openInNewTab: doors.openInNewTab,
            print: { [weak printing] in printing?.start($0, fromList: true) }),
            isInSidebar: doors.sidebar != nil, openLink: doors.openLink, log: log)
        frame = SidePanelFrame(beside: columns)
        frame.preferences = { [weak self] in self?.browser?.workspace.layout ?? TaskWorkspacePreferences() }
        frame.keep = { [weak self] in self?.browser?.workspace.layout = $0 }
        frame.onClose = { [weak self] in self?.closeBrowser() }
        frame.onEnter = { [weak self] in self?.browser?.panel.takeKeyboard() }
        layOut()
        if look.isDesign { placeNotices() }
        if let printing { place(printing) }
        followAccounts()
    }

    private func placeNotices() {
        let notices = MailNotices(center: center, window: window, log: log)
        notices.rest = { [weak self] in self?.takeKeyboard() }
        try? Grid.setColumn(notices.view, 2)
        columns.children.append(notices.view)
        self.notices = notices
    }

    private func place(_ printing: MailPrintCover) {
        printing.behind = { [weak self] in self?.slot }
        printing.rest = { [weak self] inList in
            if !inList, let thread = self?.thread { thread.takeKeyboard() } else { self?.takeKeyboard() }
        }
        try? Grid.setColumn(printing.view, 2)
        columns.children.append(printing.view)
        list.view.gotFocus.addHandler { [weak self] _, _ in self?.isKeyboardInList = true }
        list.view.lostFocus.addHandler { [weak self] _, _ in self?.isKeyboardInList = false }
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        window.resume(in: center)
        list.start()
        notices?.start()
        follow()
        log.write("showing mail")
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        generation += 1
        list.stop()
        notices?.stop()
        printing?.close()
        if let writing, writing.id == window.composition?.id { writing.pane.takeTyped() }
        window.rest(in: center)
        clear()
        drawn = nil
        placeBrowser(nil)
    }

    func select(_ key: MailThreadKey) {
        window.show(.allInboxes, in: center)
        window.select(key, in: center)
    }

    func focusSearch() {
        list.focusSearch()
    }

    func takeKeyboard() {
        if let writing { writing.pane.takeKeyboard() } else { focusList() }
    }

    private func focusList() {
        if let sidebar = doors.sidebar, !sidebar.isShown() { sidebar.restKeyboard() } else { list.focusChosen() }
    }

    func writeNew() { list.writeNew() }

    func putAside() {
        if let writing, writing.id == window.composition?.id { writing.pane.takeTyped() }
        window.leave(center)
    }

    func comeBack() {
        if isShown { window.resume(in: center) }
    }

    private func emptyPage(glyph: String, title: String, detail: String, action: Button? = nil) -> StackPanel {
        guard look.isDesign else { return MailParts.emptyPage(glyph: glyph, title: title, detail: detail, action: action) }
        return MailParts.emptyPage(glyph: glyph, title: title, detail: detail, action: action, markSize: 30,
                                   titleSize: Double(DesignTypeMetrics.section), titleWeight: 600,
                                   detailSize: Double(DesignTypeMetrics.body))
    }

    private func pageButton(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        look.isDesign ? DesignParts.button(title, action: action) : ConversationStyle.grayButton(title, action: action)
    }

    private func layOut() {
        columns.background = ComposerParts.clear
        listColumn.width = SidebarStyle.pixels(isBesideList ? 264 : 0)
        columns.columnDefinitions.append(listColumn)
        SidebarStyle.columns(columns, [SidebarStyle.auto, SidebarStyle.star])
        let line = Border()
        line.width = 1
        line.background = WindowsTheme.separator.brush
        if !isBesideList { list.view.background = SidebarStyle.clear }
        for (index, part) in [list.view, line, slot].enumerated() where isBesideList || index == 2 {
            try? Grid.setColumn(part, Int32(index))
            columns.children.append(part)
        }
        columns.sizeChanged.addHandler { [weak self] _, _ in self?.fitList() }
        hearKeys(in: columns)
        if !isBesideList { hearKeys(in: list.view) }
    }

    private func hearKeys(in part: Grid) {
        part.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, self.isShown else { return }
            if let pane = self.writing?.pane, TaskKeys.command(args.key, in: .mail) == .sendMail {
                args.handled = true
                pane.sendNow()
            } else if self.look.isDesign, self.take(args) {
                args.handled = true
            }
        }
    }

    private func take(_ args: KeyRoutedEventArgs) -> Bool {
        guard let chord = TaskKeys.chord(args.key) else { return false }
        let source = args.originalSource
        return take(chord, isHeld: args.keyStatus.wasKeyDown,
                    isInField: source is TextBox || source is RichEditBox || source is PasswordBox,
                    isInWords: source is TextBlock)
    }

    private func take(_ chord: WindowsKeyChord, isHeld: Bool, isInField: Bool = false, isInWords: Bool = true) -> Bool {
        let place = WindowsMailKey.Place(
            isWriting: window.composition != nil, showsFile: window.attachments.shown != nil, showsFolders: window.showsFolders,
            isPicking: window.picks.isActive, canUndo: center.undo.hasSomethingToUndo,
            canPrint: window.printable != nil, isPrinting: printing?.isShown == true,
            isInField: isInField, isInWords: isInWords)
        guard let key = WindowsMailKey.of(chord, at: place) else { return false }
        if !isHeld { act(on: key) }
        return true
    }

    private func act(on key: WindowsMailKey) {
        switch key {
        case .undo:
            log.write("mail: undo")
            window.undo(in: center)
        case .pickAll: window.pickAll(in: center)
        case .print: printing?.start(.paper, fromList: isKeyboardInList)
        case .closePrint: printing?.close()
        case .closeFolders: window.showsFolders = false
        case .endPicking: window.picks.clear()
        }
    }

    private var isBesideList: Bool { doors.sidebar == nil }

    private func fitList() {
        let width = columns.actualWidth
        guard width > 0, isBesideList else { return }
        listColumn.width = SidebarStyle.pixels(frame.isShown && width < 740 ? 196 : width < 760 ? 220 : 264)
    }

    private func followAccounts() {
        let (accounts, isEnabled) = withObservationTracking {
            (Set(center.accounts.map(\.id)), center.isEnabled)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followAccounts() }
        }
        window.forgetAccounts(keeping: accounts)
        if !isEnabled { window.reset() }
        if isShown { window.resume(in: center) }
    }

    private func follow() {
        guard isShown else { return }
        generation += 1
        let current = generation
        let (content, workspace, printable) = withObservationTracking {
            (read(), shownBrowser(), window.printable?.summary.id)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        printing?.follow(printable)
        draw(content)
        placeBrowser(workspace)
    }

    private func read() -> Content {
        if let id = window.composition?.id { return .writing(id) }
        if center.accounts.isEmpty {
            return switch center.accountsReading {
            case .known: .noAccounts
            case .reading: .readingAccounts
            case let .refused(reason): .accountsRefused(reason)
            }
        }
        let files = window.attachments
        files.follow(window.thread, in: center)
        let opened = openedFiles().compactMap(MailAttachmentPane.State.init)
        if !opened.isEmpty { return .attachments(opened) }
        if look.isDesign {
            let picked = window.picked(in: center)
            if !picked.isEmpty {
                return .selection(.init(keys: picked.map(\.id),
                                        menu: MailThreadMenu(picked, in: window, center)))
            }
        }
        if let thread = window.thread, let account = center.account(thread.summary.id.accountID) {
            let own = look.isDesign ? window.readingRole(in: center) : nil
            let listed = look.isDesign ? window.role(of: thread.summary, in: center) ?? .label : window.role(in: center)
            let role = own.flatMap { $0.isSetAside ? $0 : nil } ?? listed
            var pictures: [String: [String: URL]] = [:]
            for item in files.items {
                if let url = files.url(of: item), MailAttachmentFiles.showsPicture(item.file) {
                    pictures[item.messageID, default: [:]][item.file.id] = url
                }
            }
            let menu = look.isDesign ? MailThreadMenu([thread.summary], in: window, center) : nil
            let favorites = look.isDesign && center.keepsFavoritesHere ? Set(center.favorites.map(\.id)) : nil
            return .thread(.init(thread: thread, account: account, role: role, failure: window.failure?.message ?? files.saveFailure,
                                 isBusy: window.draftInHand != nil, readsFiles: files.readsFiles, pictures: pictures,
                                 menu: menu, favorites: favorites, expanded: window.reading.expanded,
                                 reading: look.isDesign
                                     ? WindowsMailReading.of(thread, account: account, role: own, in: window, center) : nil))
        }
        if window.isOpening { return .opening }
        return window.failure.map { .failure($0.message) } ?? .nothing
    }

    private func draw(_ content: Content) {
        guard content != drawn else { return }
        drawn = content
        if case .thread = content { showPictures() }
        if case let .attachments(states) = content { return showFiles(states) }
        if case let .thread(state) = content, let thread, thread.key == state.thread.summary.id {
            thread.show(state)
            return closeFiles()
        }
        if case let .selection(state) = content, let selection { return selection.show(state) }
        let hadKeyboard = hasKeyboard
        clear()
        defer { if hadKeyboard, writing == nil { focusList() } }
        switch content {
        case let .writing(id):
            let pane = MailComposePane(center: center, window: window, windowHandle: doors.windowHandle)
            pane.takesUndo = hadKeyboard
            writing = (id, pane)
            slot.child = pane.view
        case .attachments: break
        case let .selection(state):
            let page = MailSelectionPage(center: center, window: window)
            selection = page
            page.show(state)
            slot.child = page.view
            log.write("mail: a selection is shown")
        case let .thread(state):
            let pane = MailThreadPane(center: center, window: window, doors: doors)
            if look.isDesign {
                pane.takeKey = { [weak self] in self?.take($0, isHeld: $1) ?? false }
                pane.print = { [weak self] in self?.printing?.start($0) }
            }
            thread = pane
            pane.show(state)
            stage.children.append(pane.view)
            slot.child = stage
        case .opening, .readingAccounts:
            let ring = ConversationStyle.spinner(size: 16)
            if content == .readingAccounts { try? AutomationProperties.setName(ring, L10n.string("Loading mail…")) }
            ring.horizontalAlignment = .center
            ring.verticalAlignment = .center
            slot.child = ring
        case .noAccounts:
            slot.child = emptyPage(
                glyph: MailParts.Glyph.mail, title: L10n.string("No accounts in the mailbox"),
                detail: L10n.string("Connect Gmail, Outlook or another mail account in Settings › Connectors, and its inbox shows here."),
                action: doors.openConnectors.map { open in
                    pageButton(L10n.string("Open Connectors")) { open() }
                })
        case let .accountsRefused(reason):
            slot.child = emptyPage(
                glyph: ConversationStyle.Glyph.warning, title: L10n.string("Mail"), detail: reason,
                action: pageButton(L10n.string("Try again")) { [center] in center.readAccountsAgain?() })
        case let .failure(message):
            slot.child = emptyPage(
                glyph: ConversationStyle.Glyph.warning, title: L10n.string("This message could not be read"), detail: message,
                action: pageButton(L10n.string("Try again")) { [weak self] in
                    guard let self else { return }
                    self.window.select(self.window.selection, in: self.center)
                })
        case .nothing:
            slot.child = emptyPage(glyph: MailParts.Glyph.mail, title: L10n.string("Mail"),
                                   detail: L10n.string("Choose a message on the left."))
        }
    }

    private var hasKeyboard: Bool {
        thread?.hasKeyboard == true || writing?.pane.hasKeyboard == true || files.last?.hasKeyboard == true
            || KeptKeyboard(in: slot) != nil
    }

    private func openedFiles() -> [MailAttachmentViewer] {
        var opened: [MailAttachmentViewer] = [], next: MailAttachmentViewer? = window.attachments
        while let viewer = next, viewer.position != nil {
            opened.append(viewer)
            next = viewer.enclosed?.viewer
        }
        return opened
    }

    private func showFiles(_ states: [MailAttachmentPane.State]) {
        let viewers = openedFiles()
        if files.isEmpty, thread == nil || thread?.key != window.thread?.summary.id {
            let hadKeyboard = hasKeyboard
            clear()
            slot.child = stage
            if hadKeyboard { return open(states, viewers, takesKeyboard: true) }
        }
        closeFiles(to: zip(files, viewers).prefix { $0.viewer === $1 }.count)
        for (pane, state) in zip(files, states) { pane.show(state) }
        open(states, viewers, takesKeyboard: hasKeyboard)
    }

    private func open(_ states: [MailAttachmentPane.State], _ viewers: [MailAttachmentViewer], takesKeyboard: Bool) {
        for (state, viewer) in zip(states, viewers).dropFirst(files.count) {
            let pane = MailAttachmentPane(viewer: viewer, doors: .init(
                openLink: doors.openLink, takeKey: { [weak self] in self?.take($0, isHeld: $1) ?? false },
                windowHandle: doors.windowHandle))
            let under = files.last?.view ?? thread?.view
            files.append(pane)
            pane.show(state)
            stage.children.append(pane.view)
            if takesKeyboard { pane.takeKeyboard() }
            under?.visibility = .collapsed
        }
    }

    private func closeFiles(to count: Int = 0) {
        while files.count > count, let pane = files.popLast() {
            let under = files.last
            (under?.view ?? thread?.view)?.visibility = .visible
            if pane.hasKeyboard, let item = pane.item {
                if let under { under.takeKeyboard(at: item) } else { thread?.takeKeyboard(at: item) }
            }
            pane.leave()
            stage.children.removeAtEnd()
        }
    }

    private func showPictures() {
        let files = window.attachments
        for item in files.items where MailAttachmentFiles.showsPicture(item.file) && MailAttachmentFiles.isImage(item.file) {
            files.showPicture(item)
        }
    }

    private func clear() {
        thread?.close()
        thread = nil
        for pane in files { pane.leave() }
        files = []
        selection = nil
        writing?.pane.stop()
        writing = nil
        slot.child = nil
        stage.children.clear()
    }

    private func shownBrowser() -> TaskWorkspaceState? {
        guard center.isEnabled, let workspace = doors.browser(), workspace.browserClient != nil,
              TaskSurfaceNavigationProjection.browserKey(inTab: workspace.panels.trailingSurfaceID) != nil else { return nil }
        return workspace
    }

    private func placeBrowser(_ workspace: TaskWorkspaceState?) {
        guard workspace !== browser?.workspace else { return }
        let hadKeyboard = isShown && browser != nil && frame.hasKeyboard
        browser?.panel.stop()
        browser = nil
        frame.clear()
        if let workspace, let client = workspace.browserClient {
            let panel = BrowserPanel(session: TaskWorkspaceStore.mailID, workspace: workspace, client: client, log: log,
                                     attach: nil) { [weak self] in self?.closeBrowser() }
            panel.windowHandle = doors.windowHandle
            panel.isInFront = doors.isInFront
            browser = (workspace, panel)
        }
        frame.show(browser?.panel.view)
        fitList()
        browser?.panel.start()
        guard hadKeyboard, browser == nil else { return }
        takeKeyboard()
    }

    func takePage() {
        browser?.panel.takePage()
    }

    private func closeBrowser() {
        guard let workspace = browser?.workspace else { return }
        workspace.closeSidePanelTabs(workspace.panels.trailingTabs)
    }
}
