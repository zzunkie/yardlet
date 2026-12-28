import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

struct EmbeddedPageActions {
    var draft: (@MainActor (String) -> Void)?
    var scroll: (@MainActor (PageScroll) -> Void)?
    var conversation: (@MainActor () -> String?)?
    var comesBack: (@MainActor () -> Bool)?
    var keepPlace: (@MainActor (_ block: FrameworkElement, _ change: @MainActor () -> Void) -> Void)?

    @MainActor
    func change(_ block: FrameworkElement, _ change: @MainActor () -> Void) {
        guard let keepPlace, block.xamlRoot != nil else { return change() }
        keepPlace(block, change)
    }
}

@MainActor
final class EmbeddedPageBlock {
    private static let nearby = 400.0
    private static let firstHeight = 240.0
    private static let connectorHeight = 120.0
    static let maximumHeight = 1_200.0
    private static let connectorMaximumHeight = 600.0

    private let title: String
    private let page: EmbeddedPage
    private let keptHeight: String?
    private let actions: EmbeddedPageActions
    private let stage = Grid()
    private let place = Grid()
    private let backdrop = Border()
    private let outline = Border()
    private let waiting = Border()
    private var expandButton: Border?
    private let failurePlace = Border()
    private var makeFailure: (@MainActor () -> UIElement)?
    private var isNear = false

    static func visualization(_ visualization: CodexVisualization, links: ConversationLinks) -> UIElement {
        let workspace = links.workspace
        let file = links.openFile == nil ? nil : CodexVisualizationPage.fileURL(visualization.file, workspace: workspace)
        let key = "codex-visualization:" + (file?.absoluteString ?? visualization.file)
        var openFile: (@MainActor () -> Void)?
        if let file, let open = links.openFile { openFile = { open(file) } }
        return drawn(title: visualization.title, key: key, links: links, openFile: openFile) { state in
            guard file != nil else { throw CodexVisualizationPage.Problem.notAllowed }
            return try await CodexVisualizationPage.load(file: visualization.file, workspace: workspace, state: state)
        }
    }

    static func widget(_ widget: ConversationWidget, id: String, links: ConversationLinks) -> UIElement {
        drawn(title: widget.title.isEmpty ? L10n.string("Visualization") : widget.title, key: "yardlet-widget:" + id, links: links,
              openFile: nil, source: widget.code) { state in
            await Task.detached(priority: .userInitiated) {
                CodexVisualizationPage(html: CodexVisualizationPage.page(widget.code, kit: nil, state: state,
                                                                          stylesheet: YardletWidgetTheme.stylesheet),
                                       policy: CodexVisualizationPage.policy)
            }.value
        }
    }

    static func connector(_ connector: ConversationConnectorView, host: ConnectorViewHost, links: ConversationLinks,
                          fallback: @escaping @MainActor () -> UIElement) -> UIElement {
        let doors = EmbeddedPage.Doors(openLink: links.open, scroll: links.pages.scroll)
        let page = EmbeddedPage(height: connectorHeight, maximumHeight: connectorMaximumHeight, doors: doors) {
            let (read, bridge) = try await host.load(connector, openLink: links.open)
            return EmbeddedPage.Contents(html: read.html, policy: read.csp.header, kind: .connector(bridge),
                                         hasBorder: read.prefersBorder != false)
        }
        let block = EmbeddedPageBlock(title: L10n.string("Connector view"), page: page, keptHeight: nil, actions: links.pages)
        block.makeFailure = { [weak block] in
            let stack = StackPanel()
            stack.spacing = 8
            stack.children.append(fallback())
            stack.children.append(link(L10n.string("Show view again")) { block?.page.retry() })
            return stack
        }
        return block.build(source: nil, openFile: nil)
    }

    private static func drawn(title: String, key: String, links: ConversationLinks, openFile: (@MainActor () -> Void)?,
                              source: String? = nil,
                              page makePage: @escaping @MainActor (String?) async throws -> CodexVisualizationPage) -> UIElement {
        let states = CodexVisualizationStates.shared
        let doors = EmbeddedPage.Doors(openLink: links.open, followUp: links.pages.draft, scroll: links.pages.scroll,
                                       saveState: { states.save($0, for: key) })
        let page = EmbeddedPage(height: EmbeddedPages.shared.height(key) ?? firstHeight, maximumHeight: maximumHeight, doors: doors) {
            let state = states.state(key)
            let made = try await makePage(state)
            return EmbeddedPage.Contents(html: made.html, policy: made.policy, kind: .visualization)
        }
        let block = EmbeddedPageBlock(title: title, page: page, keptHeight: key, actions: links.pages)
        block.makeFailure = { [weak block] in
            failureCard(title: title, retry: { block?.page.retry() }, openFile: openFile)
        }
        return block.build(source: source, openFile: openFile)
    }

    private init(title: String, page: EmbeddedPage, keptHeight: String?, actions: EmbeddedPageActions) {
        self.title = title
        self.page = page
        self.keptHeight = keptHeight
        self.actions = actions
        let conversation = actions.conversation?()
        page.comesBack = { actions.conversation?() == conversation && actions.comesBack?() != false }
    }

    private func build(source: String?, openFile: (@MainActor () -> Void)?) -> UIElement {
        let radius = ConversationStyle.corners(8)
        backdrop.background = WindowsTheme.subtleFill.brush
        backdrop.cornerRadius = radius
        outline.borderBrush = WindowsTheme.separator.brush
        outline.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        outline.cornerRadius = radius
        outline.isHitTestVisible = false
        outline.visibility = .collapsed
        waiting.horizontalAlignment = .center
        waiting.verticalAlignment = .center
        stage.cornerRadius = radius
        stage.background = ConversationStyle.clear.brush
        for part in [backdrop, place, waiting, outline] as [UIElement] { stage.children.append(part) }
        if keptHeight != nil {
            let expand = expandCard()
            expandButton = expand
            stage.children.append(expand)
            ConversationStyle.revealOnHover(expand, in: stage)
        }
        try? AutomationProperties.setName(stage, title)
        page.show(in: place)
        page.doors.menu = { [weak self] in
            guard let self else { return [] }
            var actions: [EmbeddedPage.MenuAction] = []
            if self.keptHeight != nil, !self.page.isExpanded {
                actions.append(EmbeddedPage.MenuAction(title: L10n.string("Expand visualization")) { [weak self] in self?.expand() })
            }
            if let html = source ?? (self.keptHeight == nil ? self.page.html : nil) {
                actions.append(EmbeddedPage.MenuAction(title: L10n.string("Copy HTML")) { _ = ConversationStyle.copy(html) })
            }
            if let openFile { actions.append(EmbeddedPage.MenuAction(title: L10n.string("Open file"), action: openFile)) }
            return actions
        }
        page.onChange = { [weak self] in self?.changed() }
        let view = Grid()
        view.children.append(stage)
        view.children.append(failurePlace)
        view.followNearness(within: Self.nearby) { self.moved(isNear: $0) }
        view.onLeavingPage { self.leave() }
        view.actualThemeChanged.addHandler { sender, _ in
            if let sender { self.page.setDark(sender.actualTheme == .dark) }
        }
        update()
        return view
    }

    private func moved(isNear: Bool) {
        guard isNear != self.isNear else { return }
        self.isNear = isNear
        if isNear { EmbeddedPages.shared.seen(page) } else { leave() }
    }

    private func leave() {
        guard !page.isExpanded else { return }
        EmbeddedPages.shared.left(page)
        if page.comesBack?() == false { page.park() }
    }

    private func changed() {
        let failed = stage.visibility == .collapsed
        guard stage.height != page.height || failed != (page.state == .failed) else { return update() }
        actions.change(failed ? failurePlace : stage) { update() }
    }

    private func update() {
        let isLive = page.state == .live, hasFailed = page.state == .failed
        if let keptHeight, isLive { EmbeddedPages.shared.keep(page.height, for: keptHeight) }
        stage.height = page.height
        stage.visibility = hasFailed ? .collapsed : .visible
        place.opacity = isLive ? 1 : 0
        backdrop.visibility = isLive ? .collapsed : .visible
        showWaiting(page.state == .loading)
        outline.visibility = keptHeight == nil && isLive && page.hasBorder ? .visible : .collapsed
        expandButton?.visibility = isLive && !page.isExpanded ? .visible : .collapsed
        showFailure(hasFailed)
    }

    private func showWaiting(_ isWaiting: Bool) {
        guard isWaiting != (waiting.child != nil) else { return }
        let ring = isWaiting ? ConversationStyle.spinner(size: 16) : nil
        if let ring { try? AutomationProperties.setName(ring, L10n.string("Loading")) }
        waiting.child = ring
    }

    private func showFailure(_ hasFailed: Bool) {
        if hasFailed, failurePlace.visibility != .visible { failurePlace.child = makeFailure?() }
        failurePlace.visibility = hasFailed ? .visible : .collapsed
    }

    private func expandCard() -> Border {
        let name = L10n.string("Expand visualization")
        let mark = ConversationStyle.icon("\u{E740}", size: 13)
        let button = ConversationStyle.plainButton(mark, name: name) { [weak self] in self?.expand() }
        button.padding = Thickness(left: 5, top: 4, right: 5, bottom: 4)
        try? ToolTipService.setToolTip(button, name)
        let card = Border()
        card.padding = Thickness(left: 4, top: 4, right: 4, bottom: 4)
        card.margin = Thickness(left: 6, top: 6, right: 6, bottom: 6)
        card.background = WindowsTheme.elevated.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(6)
        card.horizontalAlignment = .right
        card.verticalAlignment = .top
        card.child = button
        return card
    }

    private func expand() {
        guard page.state == .live, !page.isExpanded, let root = stage.xamlRoot else { return }
        Task {
            await EmbeddedPageDialog.show(page, title: title, over: root)
            update()
            if !isNear { leave() }
        }
    }

    private static func failureCard(title: String, retry: @escaping @MainActor () -> Void,
                                    openFile: (@MainActor () -> Void)?) -> UIElement {
        let lacksRuntime = !AppBrowser.isAvailable
        let mark = Border()
        mark.width = 28
        mark.height = 28
        mark.background = WindowsTheme.selectedFill.brush
        mark.cornerRadius = ConversationStyle.corners(7)
        mark.child = ConversationStyle.icon("\u{E9D2}", size: 13)
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        let heading = ConversationStyle.prose(title, semibold: true)
        heading.maxLines = 2
        heading.textTrimming = .characterEllipsis
        words.children.append(heading)
        words.children.append(ConversationStyle.prose(lacksRuntime ? WebPageHostError.noRuntime.localizedDescription
                                                          : L10n.string("Visualization unavailable on this device."),
                                                      size: ConversationStyle.captionSize, tone: .secondary))
        let row = Grid()
        row.columnSpacing = 10
        var columns: [UIElement] = [mark, words, link(L10n.string("Show view again"), action: retry)]
        if lacksRuntime { columns.append(link(L10n.string("Get WebView2 Runtime"), action: BrowserPanelParts.openRuntimePage)) }
        if let openFile { columns.append(link(L10n.string("Open file"), action: openFile)) }
        for (index, element) in columns.enumerated() {
            let column = ColumnDefinition()
            column.width = GridLength(value: index == 1 ? 1 : 0, gridUnitType: index == 1 ? .star : .auto)
            row.columnDefinitions.append(column)
            if let element = element as? FrameworkElement { try? Grid.setColumn(element, Int32(index)) }
            row.children.append(element)
        }
        let card = Border()
        card.padding = Thickness(left: 12, top: 10, right: 12, bottom: 10)
        card.background = WindowsTheme.subtleFill.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(9)
        card.child = row
        return card
    }

    private static func link(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let words = ConversationStyle.text(title, size: ConversationStyle.captionSize, selectable: false, wraps: false)
        words.foreground = WindowsTheme.accentText.brush
        let button = ConversationStyle.plainButton(words, name: title, action: action)
        button.verticalAlignment = .center
        return button
    }
}

@MainActor
private enum EmbeddedPageDialog {
    private static let width = 1_064.0

    static func show(_ page: EmbeddedPage, title: String, over root: XamlRoot) async {
        let place = Grid(), dialog = ContentDialog()
        let resize = {
            place.width = max(320, min(width, Double(root.size.width) - 120))
            place.height = max(240, Double(root.size.height) - 220)
        }
        resize()
        for name in ["ContentDialogMaxWidth", "ContentDialogMaxHeight"] { _ = dialog.resources?.insert(name, 100_000.0) }
        dialog.title = title
        dialog.content = place
        dialog.closeButtonText = L10n.string("Done")
        dialog.place(over: root)
        let changed = root.changed.addHandler { _, _ in resize() }
        page.expand(in: place) { try? dialog.hide() }
        QAEventLog.shared.write("embedded page: expanded")
        _ = try? await dialog.showAsync()?.get()
        changed.dispose()
        page.expand(in: nil)
        QAEventLog.shared.write("embedded page: back in its row")
    }
}
