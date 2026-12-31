import Foundation
import Observation
import UWP
import WinSDK
import WinUI
import YardletRemote

@MainActor
final class RemoteBrowserPane {
    private enum Cover: Equatable {
        case page(RemoteBrowserModel.Cover, away: String?)
        case elsewhere
    }

    private struct Shown: Equatable {
        var host: String
        var tab: RemoteBrowserTab?
        var mode: RemoteTabViewportMode
        var note: RemoteTabViewportNote?
        var isHolding: Bool
        var heldPresses: Int
        var isConnected: Bool
        var canControl: Bool
        var isHere: Bool
        var cover: RemoteBrowserModel.Cover
        var awayLine: String
        var refusal: String?
        var wait: String?
        var cancelsPrint = false
        var isPrint = false
        var bars: Bars
    }

    private struct Bars: Equatable {
        var handoff: String?
        var reason = ""
        var permission: RemoteTabPermission?
        var isAnswering = false
    }

    private static let waitRest: Duration = .seconds(1)

    let view = Grid()
    let headerActions: [FrameworkElement]
    var performOnTabs: @MainActor (BrowserPanelCommand) -> Void = { _ in }
    var onLeave: @MainActor () -> Void = {}
    private(set) var hasKeyboard = false
    private var barPlace = NewPlace()
    private var handoffBar: Border?
    private let id = Foundation.UUID()
    private let model: RemoteHostModel
    private let taskID: String
    private let log: QAEventLog
    private let page: RemoteBrowserPage
    private let hold = BrowserAgentHold()
    private let back = BrowserPanelParts.tool("\u{E76B}", L10n.string("Back"))
    private let forward = BrowserPanelParts.tool("\u{E76C}", L10n.string("Forward"))
    private let reload = BrowserPanelParts.tool("\u{E72C}", L10n.string("Reload"))
    private let size = BrowserPanelParts.tool("\u{E9A6}", L10n.string("Page Size"))
    private let address = TextBox()
    private let toolbar = Grid()
    private let bars = StackPanel()
    private let refusal = StackPanel()
    private let wait = StackPanel()
    private var closedWait: String?
    private lazy var lateWait = LateSign(after: Self.waitRest) { [weak self] _ in self?.drawWait() }
    private let cover = Border()
    private let note = Border()
    private let noteText = ConversationStyle.prose("", size: ConversationStyle.calloutSize, semibold: true)
    private let agent = BrowserAgentSign()
    private var surface: String?
    private var shown: Shown?
    private var drawnCover: Cover?
    private var hasPicture = false
    private var isAddressFocused = false
    private var isAddressSent = false
    private var waitsForPage = false
    private var reads = 0
    private var isStopped = false

    private var browser: RemoteBrowserModel { model.browser }

    init(model: RemoteHostModel, taskID: String, log: QAEventLog) {
        self.model = model
        self.taskID = taskID
        self.log = log
        page = RemoteBrowserPage(browser: model.browser, log: log)
        headerActions = [agent.view]
        layOut()
        connect()
    }

    var windowHandle: @MainActor () -> UInt64 {
        get { page.windowHandle }
        set { page.windowHandle = newValue }
    }

    func start() {
        browser.enter(id, taskID: taskID) { [weak page = self.page] in page?.fit() }
        page.onNewPicture = { [weak self] in self?.look() }
        page.heightWithoutBars = { [weak self] in self.map { $0.view.actualHeight - $0.toolbar.actualHeight } ?? 0 }
        page.start()
        follow()
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        reads += 1
        page.stop()
        if WebPageKeys.hostPane === self { WebPageKeys.hostPane = nil }
        browser.leave(id)
    }

    private func look() {
        guard !isStopped, browser.taskID == taskID else { return }
        let window = windowHandle(), isSeen = window == 0 || WindowsSight.isSeen(window)
        browser.setSeen(isSeen, in: id)
        if !isSeen { WindowsSight.shared.whenSeen(window, .panel, id) { [weak self] in self?.look() } }
    }

    func show(_ surface: String) {
        guard surface != self.surface else { return }
        self.surface = surface
        watch()
    }

    private func watch() {
        guard let surface, browser.watchedSurface(in: taskID) != surface else { return }
        browser.selectSurfaceTab(surface, taskID: taskID)
    }

    func takeKeyboard() {
        if BrowserTabAddress.isBlank(browser.watchedTab?.url), browser.canControlTabs { focusAddress() } else { focusShown() }
    }

    func takeAddress() -> Bool {
        guard browser.canControlTabs || !isCovered else { return false }
        if browser.canControlTabs { focusAddress() } else { page.focus() }
        return true
    }

    func take(_ press: TerminalKeys.Press, isHeld: Bool = false) -> Bool {
        if let command = BrowserPanelCommand.of(press, inPage: page.hasKeyboard, table: WindowsShortcutPreferences.shared.table),
           perform(command) { return true }
        return page.take(press, isHeld: isHeld)
    }

    private func perform(_ command: BrowserPanelCommand) -> Bool {
        switch command {
        case .focusAddress: focusAddress()
        case .reload, .reloadIgnoringCache: navigate("reload")
        case .back: navigate("back")
        case .forward: navigate("forward")
        case .newTab, .closeTab, .nextTab, .previousTab, .selectTab: performOnTabs(command)
        case .find, .findNext, .findPrevious, .print, .devTools, .reopenClosedTab, .zoom: return false
        }
        return true
    }

    private func navigate(_ action: String) {
        browser.input(RemoteTabInput(kind: .navigate, action: action))
    }

    private func focusAddress() {
        guard address.isEnabled else { return }
        _ = try? address.focus(.programmatic)
        try? address.selectAll()
    }

    private func focusShown() {
        guard let shown, shown.isHere else { return }
        if shown.cover == .none { page.focus() } else { focusAddress() }
    }

    private func leaveControl() {
        if !WindowKeyboard.waits(for: view, { [weak self] in self?.leaveControl() }) { focusShown() }
    }

    private var isCovered: Bool { shown.map { !$0.isHere || $0.cover != .none } ?? true }

    private func enterPage() {
        guard waitsForPage, isAddressFocused, !isCovered,
              !WindowKeyboard.waits(for: view, { [weak self] in self?.enterPage() }) else { return }
        isAddressSent = false
        page.focus()
    }

    private func follow() {
        guard !isStopped else { return }
        reads += 1
        let read = reads
        let next = withObservationTracking {
            let isHere = browser.taskID == taskID, tab = isHere ? browser.watchedTab : nil
            let isPrint = tab?.waiting == RemoteProtocol.printWait
            return Shown(host: model.name, tab: tab, mode: browser.viewportMode, note: browser.viewportNote,
                         isHolding: isHere && browser.isAgentHolding, heldPresses: browser.heldPresses,
                         isConnected: model.looksConnected, canControl: browser.canControlTabs, isHere: isHere,
                         cover: browser.cover(isConnected: model.isConnected, isShortlyAway: model.isShortlyAway,
                                              hasPicture: hasPicture || browser.standIn != nil),
                         awayLine: model.awayLine, refusal: browser.refusal,
                         wait: isHere && (browser.refusal == nil || isPrint) ? browser.waitNotice(host: model.name) : nil,
                         cancelsPrint: isHere && browser.cancelsPrint, isPrint: isPrint,
                         bars: Bars(handoff: tab?.requestId, reason: tab?.reason ?? "",
                                    permission: isHere ? browser.shownPermission : nil,
                                    isAnswering: tab?.requestId.map { model.asks.waits(Self.handoffKey($0)) } == true))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.follow()
            }
        }
        guard next != shown else { return }
        let before = shown
        shown = next
        draw(next, before: before)
    }

    private func draw(_ next: Shown, before: Shown?) {
        if before?.host != next.host { page.describe(L10n.format("Browser page on %@", next.host)) }
        BrowserPanelParts.enable(back, next.tab?.canGoBack == true) { [weak self] in self?.leaveControl() }
        BrowserPanelParts.enable(forward, next.tab?.canGoForward == true) { [weak self] in self?.leaveControl() }
        BrowserPanelParts.enable(reload, next.tab != nil) { [weak self] in self?.leaveControl() }
        address.isEnabled = next.canControl
        if before?.tab?.url != next.tab?.url, !isAddressFocused { showAddress() }
        if before?.mode != next.mode { drawMode(next.mode) }
        agent.show(next.tab?.agentDriving == true || next.tab?.agentHolding == true)
        page.isSecret = next.tab?.passwordField == true
        page.isHeld = next.isHolding
        hold.show(next.isHolding)
        if before?.isConnected != next.isConnected { hold.allowTaking(next.isConnected) }
        if next.isHolding, let before, before.heldPresses != next.heldPresses { hold.answer() }
        if let words = next.note?.words { WholeWords.show(words, in: noteText) }
        note.visibility = next.note == nil ? .collapsed : .visible
        var answered = before?.bars
        answered?.isAnswering = next.bars.isAnswering
        if answered != next.bars { barPlace.appear() }
        if answered == next.bars, before?.host == next.host {
            showAnswering(next.bars.isAnswering)
        } else {
            drawBars(next.bars, host: next.host)
        }
        if before?.refusal != next.refusal { drawRefusal(next.refusal) }
        if next.wait == nil && browser.refusal == nil || before?.tab?.tabId != next.tab?.tabId { closedWait = nil }
        lateWait.show(next.wait != nil && !next.isPrint)
        let waitChanged = before?.wait != next.wait || before?.cancelsPrint != next.cancelsPrint
        if waitChanged, next.isPrint || before?.isPrint == true || lateWait.isShown { drawWait() }
        drawCover(next)
        enterPage()
    }

    private func showAddress() {
        let url = shown?.tab?.url
        let words = BrowserTabAddress.isBlank(url) ? "" : url ?? ""
        address.text = words
        try? ToolTipService.setToolTip(address, words.isEmpty ? nil : words)
    }

    private func drawMode(_ mode: RemoteTabViewportMode) {
        (size.content as? FontIcon)?.glyph = switch mode {
        case .auto: "\u{E9A6}"
        case .mobile: "\u{E8EA}"
        case .desktop: "\u{E7F4}"
        }
        try? AutomationProperties.setItemStatus(size, mode.title)
    }

    private func drawCover(_ next: Shown) {
        let wanted: Cover = next.isHere ? .page(next.cover, away: next.cover == .away ? next.awayLine : nil) : .elsewhere
        guard wanted != drawnCover else { return }
        drawnCover = wanted
        let held = KeptKeyboard(in: cover)
        cover.child = element(for: wanted, host: next.host)
        cover.visibility = cover.child == nil ? .collapsed : .visible
        cover.background = wanted == .page(.loading, away: nil) ? nil : WindowsTheme.canvas.brush
        log.write("host page cover: \(next.isHere ? "\(next.cover)" : "elsewhere")")
        if let held, !held.returns(to: cover) { leaveControl() }
    }

    private func element(for cover: Cover, host: String) -> UIElement? {
        switch cover {
        case .page(.none, _): return nil
        case .page(.loading, _):
            let ring = ConversationStyle.spinner(size: 18)
            ring.horizontalAlignment = .center
            ring.verticalAlignment = .center
            return ring
        case .page(.noTabs, _):
            return MailParts.placeholder(glyph: "\u{E774}", title: L10n.string("No browser tabs"),
                                         detail: L10n.format("This task's browser tabs on %@ show here.", host))
        case let .page(.away, line):
            return MailParts.placeholder(glyph: "\u{E774}", title: line ?? "",
                                         detail: L10n.format("This task's browser tabs on %@ show here.", host))
        case .page(.unlisted, _):
            return MailParts.placeholder(glyph: ConversationStyle.Glyph.warning, title: L10n.string("The browser tabs couldn't be read."),
                                         detail: L10n.format("%@ didn't send this task's tabs.", host), action: tryAgain())
        case .page(.late, _):
            return MailParts.placeholder(glyph: "\u{E774}", title: L10n.string("No picture of this page yet"),
                                         detail: L10n.format("It may still be loading on %@, or have stopped there.", host),
                                         action: tryAgain())
        case .page(.outsideFile, _):
            return MailParts.placeholder(glyph: "\u{E8A5}", title: L10n.format("This page shows only on %@.", host),
                                         detail: L10n.string("It is a file outside this task's folders."))
        case .elsewhere:
            return MailParts.placeholder(glyph: "\u{E8A7}", title: L10n.string("Browser"),
                                         detail: L10n.string("This browser is open in a separate window."),
                                         action: ConversationStyle.grayButton(L10n.string("Show")) { [weak self] in self?.watch() })
        }
    }

    private static func handoffKey(_ request: String) -> String { "handoff \(request)" }

    private func tryAgain() -> Button {
        ConversationStyle.grayButton(L10n.string("Try again")) { [weak self] in self?.browser.tryAgain() }
    }

    private func showAnswering(_ isAnswering: Bool) {
        if let handoffBar { PressUnderWay.show(isAnswering, on: handoffBar) }
    }

    private func drawBars(_ next: Bars, host: String) {
        let held = KeptKeyboard(in: bars)
        bars.children.clear()
        handoffBar = nil
        if let request = next.handoff {
            let answer: @MainActor (RemoteHandoffAnswer) -> Void = { [weak self] answer in
                guard let self, self.barPlace.takesPress else { return }
                let model = self.model, taskID = self.taskID
                model.asks.ask(Self.handoffKey(request)) { [weak model] in
                    await model?.perform(.answerHandoff(taskID: taskID, requestID: request, answer: answer)) == true
                }
            }
            let bar = BrowserPanelParts.handoff(next.reason, decline: { answer(.decline) }, done: { answer(.done) })
            handoffBar = bar
            showAnswering(next.isAnswering)
            BrowserPanelParts.append(bar, named: "handoff \(request)", to: bars)
        }
        if let permission = next.permission {
            let prompt = BrowserPermissionPrompt(id: permission.prompt, origin: permission.origin,
                                                 permissions: permission.permissions)
            BrowserPanelParts.append(BrowserPanelParts.permission(BrowserPanelText.question(prompt, host: host)) { [weak self] in
                guard let self, self.barPlace.takesPress else { return }
                self.browser.answerPermission(RemoteTabPermissionAnswer($0), to: permission.prompt)
            }, named: "permission \(permission.prompt)", to: bars)
        }
        BrowserPanelParts.giveKeyboard(back: held, in: bars) { [weak self] in self?.focusShown() }
        let words = [next.handoff.map { _ in "handoff" }, next.permission.map { _ in "permission" }].compactMap { $0 }
        log.write("host page bars: \(words)")
    }

    private func drawWait() {
        guard !isStopped else { return }
        let held = KeptKeyboard(in: wait)
        wait.children.clear()
        if let words = shown?.wait, words != closedWait {
            let cancel = shown?.cancelsPrint == true
                ? ConversationStyle.grayButton(L10n.string("Cancel")) { [weak self] in self?.browser.cancelPrint() } : nil
            let close = BrowserPanelParts.closeButton { [weak self] in
                self?.closedWait = words
                self?.drawWait()
            }
            var actions: [UIElement] = []
            if let cancel { actions.append(cancel) }
            actions.append(close)
            BrowserPanelParts.append(BrowserPanelParts.bar(shown?.isPrint == true ? "\u{E749}" : "\u{E7C9}", words, actions: actions),
                                     named: "wait", to: wait)
            if let cancel { KeptKeyboard.name(cancel, "wait cancel") }
            KeptKeyboard.name(close, "wait close")
        }
        BrowserPanelParts.giveKeyboard(back: held, in: wait) { [weak self] in self?.focusShown() }
        log.write("host page wait: \(wait.children.size == 0 ? "gone" : "shown")")
    }

    private func drawRefusal(_ words: String?) {
        let held = KeptKeyboard(in: refusal)
        refusal.children.clear()
        if let words {
            BrowserPanelParts.append(BrowserPanelParts.bar(ConversationStyle.Glyph.warning, words, actions: [
                BrowserPanelParts.closeButton { [weak self] in self?.browser.refusal = nil }
            ]), named: "refusal", to: refusal)
        }
        BrowserPanelParts.giveKeyboard(back: held, in: refusal) { [weak self] in self?.focusShown() }
        log.write("host page refusal: \(words == nil ? "gone" : "shown")")
    }
}

extension RemoteBrowserPane {
    private func layOut() {
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        toolbar.minHeight = 40
        toolbar.columnSpacing = 6
        toolbar.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        toolbar.borderBrush = WindowsTheme.separator.brush
        toolbar.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        SidebarStyle.columns(toolbar, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        let arrows = ConversationStyle.row([back, forward, reload], spacing: 2)
        arrows.verticalAlignment = .center
        SidebarStyle.styleSearch(address, cornerRadius: 7, fill: WindowsTheme.subtleFill, isAddress: true)
        address.placeholderText = L10n.string("Search or enter address")
        BrowserPanelParts.useCodeFont(address)
        CodeFont.shared.follow(self) { [weak self] in
            if let self { BrowserPanelParts.useCodeFont(self.address) }
        }
        address.minHeight = 30
        address.padding = Thickness(left: 10, top: 5, right: 10, bottom: 4)
        address.verticalAlignment = .center
        address.isSpellCheckEnabled = false
        address.isTextPredictionEnabled = false
        try? AutomationProperties.setName(address, L10n.string("Search or enter address"))
        for (column, part) in ([arrows, address, size] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(part, Int32(column))
            toolbar.children.append(part)
        }
        noteText.verticalAlignment = .center
        note.child = noteText
        note.padding = Thickness(left: 12, top: 5, right: 12, bottom: 6)
        note.margin = Thickness(left: 0, top: 12, right: 0, bottom: 0)
        note.cornerRadius = ComposerParts.corners(15)
        note.background = WindowsTheme.elevated.brush
        note.borderBrush = WindowsTheme.separator.brush
        note.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        note.horizontalAlignment = .center
        note.isHitTestVisible = false
        note.visibility = .collapsed
        cover.visibility = .collapsed
        for bar in [refusal, wait] { bar.background = WindowsTheme.canvas.brush }
        let over = StackPanel()
        over.verticalAlignment = .top
        for part in [refusal, wait, note] as [UIElement] { over.children.append(part) }
        let area = Grid()
        for part in [page.view, cover, over, hold.view] as [UIElement] { area.children.append(part) }
        for (row, part) in ([toolbar, bars, area] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(part, Int32(row))
            view.children.append(part)
        }
        try? AutomationProperties.setName(view, L10n.string("Browser"))
    }

    private func connect() {
        back.click.addHandler { [weak self] _, _ in self?.navigate("back") }
        forward.click.addHandler { [weak self] _, _ in self?.navigate("forward") }
        reload.click.addHandler { [weak self] _, _ in self?.navigate("reload") }
        size.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            try? self.sizeMenu().showAt(self.size)
        }
        hold.takeControl = { [weak self] in
            guard let self, self.model.isConnected else { return }
            self.browser.takeControl()
            self.focusShown()
        }
        page.onPicture = { [weak self] hasPicture in
            guard let self, !self.isStopped else { return }
            self.hasPicture = hasPicture
            if self.shown != nil { self.follow() }
        }
        address.gotFocus.addHandler { [weak self] _, _ in
            self?.isAddressFocused = true
            Task { [weak self] in try? self?.address.selectAll() }
        }
        address.lostFocus.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.isAddressFocused = false
            self.waitsForPage = false
            if !self.isAddressSent { self.showAddress() }
            self.isAddressSent = false
        }
        address.previewKeyDown.addHandler { [weak self] _, args in
            self?.waitsForPage = false
            guard let self, let args, args.key.rawValue == VK_RETURN || args.key.rawValue == VK_ESCAPE else { return }
            args.handled = true
            let text = self.address.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if args.key.rawValue == VK_RETURN, !text.isEmpty {
                self.isAddressSent = true
                self.browser.openAddress(text)
            }
            guard self.isCovered else { return self.page.focus() }
            if self.isAddressSent {
                self.waitsForPage = true
            } else {
                self.showAddress()
                try? self.address.selectAll()
            }
        }
        view.gotFocus.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.hasKeyboard = true
            WebPageKeys.hostPane = self
        }
        view.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
    }

    private func sizeMenu() -> MenuFlyout {
        let menu = MenuFlyout()
        for mode in RemoteTabViewportMode.allCases {
            let item = RadioMenuFlyoutItem()
            item.text = mode.title
            item.groupName = "host page size"
            item.isChecked = mode == browser.viewportMode
            item.click.addHandler { [weak self] _, _ in self?.browser.viewportMode = mode }
            menu.items.append(item)
        }
        return menu
    }
}
