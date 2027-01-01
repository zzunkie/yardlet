import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

struct ConversationLinks {
    var workspace: URL?
    var runInTerminal: (@MainActor (String) -> Void)?
    var openTask: (@MainActor (TaskLink, TaskLinkPlace?) -> Void)?
    var openFile: (@MainActor (URL) -> Void)?
    var openCopy: (@MainActor (URL, HostFileOpening.Place) -> Void)?
    var openInPanel: (@MainActor (URL) -> Void)?
    var openWeb: (@MainActor (URL) -> Void)?
    var openHostPage: (@MainActor (URL) -> Void)?
    var openChanges: (@MainActor (String) -> Void)?
    var startSuggestedTask: (@MainActor (String) -> Void)?
    var openSettings: (@MainActor (SettingsDestination) -> Void)?
    var schedules: ConversationScheduleDoors?
    var pages = EmbeddedPageActions()
    var webImages: TranscriptWebImages?
    var opensOnlyPages = false
    var filesAreOnHost = false
    var hostDocument: RemoteMarkdownDocument?
    var hostPictures: HostPictures?

    struct Doors: Equatable {
        let tasks: Bool
        let files: Bool
        let changes: Bool
        let settings: Bool
        let schedules: Bool
        let hostPages: Bool
    }

    var doors: Doors {
        Doors(tasks: openTask != nil, files: openFile != nil, changes: openChanges != nil, settings: openSettings != nil,
              schedules: schedules != nil, hostPages: filesAreOnHost && openInPanel != nil)
    }

    var ofSubagent: ConversationLinks {
        var links = self
        links.runInTerminal = nil
        links.startSuggestedTask = nil
        links.pages = EmbeddedPageActions(conversation: pages.conversation, comesBack: pages.comesBack)
        return links
    }

    static func isPage(_ url: URL) -> Bool { ConversationLinkKind(url) == .web }

    @MainActor
    func run(_ command: AgentCommandInTerminal?) -> (@MainActor () -> Void)? {
        guard let runInTerminal, let command, !command.needsBash || WindowsGitBash.installed != nil else { return nil }
        return {
            let terminal = ShellLaunchEnvironment.userLoginShell().executable
            if let text = command.text(bash: WindowsGitBash.installed, terminal: terminal) { runInTerminal(text) }
        }
    }

    func words(_ content: TranscriptInlineContent, found files: [String: URL] = [:]) -> AttributedString {
        guard openFile != nil else { return content.attributed }
        return filesAreOnHost ? RemoteFileReference.links(in: content.attributed, of: hostDocument)
            : content.resolved(relativeTo: workspace, found: files)
    }

    func waitingFiles(in words: AttributedString) -> (names: [String], folder: URL)? {
        guard openFile != nil, !filesAreOnHost, let workspace else { return nil }
        let names = TranscriptFileReference.waiting(in: words, workspace: workspace)
        return names.isEmpty ? nil : (names, workspace)
    }

    func placed(_ url: URL) -> URL? {
        guard let hostDocument else { return url }
        return hostDocument.link(url)
    }

    func target(_ url: URL) -> URL? {
        switch ConversationLinkKind(url) {
        case .task: openTask == nil ? nil : url
        case .file where openFile == nil: nil
        case .file where filesAreOnHost: RemoteFileReference.location(url) == nil ? nil : url
        case .file: url.isFileURL ? TranscriptFileReference.placed(url, in: workspace) : nil
        case .web: ConversationLinkPolicy.externalURL(url)
        case .other: opensOnlyPages ? nil : ConversationLinkPolicy.externalURL(url)
        case .place: nil
        }
    }

    @MainActor
    func help(_ url: URL) -> String {
        switch ConversationLinkKind(url) {
        case .task: L10n.string("Open task")
        case .file: path(url)
        default: url.absoluteString
        }
    }

    private func path(_ url: URL) -> String {
        filesAreOnHost ? RemoteFileReference.location(url)?.relativePath ?? "" : ConversationLinkMenu.copiedPath(url)
    }

    @MainActor
    func open(_ url: URL) {
        switch ConversationLinkKind(url) {
        case let .task(link): openTask?(link, TaskKeys.isControlDown ? .newTab : nil)
        case .file: if let openHostPage, RemoteFileReference.pagePath(url) != nil { openHostPage(url) } else { openFile?(url) }
        case .web: if let open = openWeb ?? openInPanel { open(url) } else { WindowsBrowser.openLink(url) }
        case .place: break
        case .other: WindowsBrowser.openLink(url)
        }
    }

    @MainActor
    func text(_ words: String, to url: URL?, size: Double, color: ThemeColor = WindowsTheme.text) -> TextBlock {
        let block = ConversationStyle.text("", size: size, wraps: false)
        let run = Run()
        run.text = words
        guard let url = url.flatMap(target) else {
            block.inlines.append(run)
            return block
        }
        let link = Hyperlink()
        link.foreground = color.brush
        link.underlineStyle = .none
        link.inlines.append(run)
        link.click.addHandler { _, _ in open(url) }
        block.inlines.append(link)
        TextMenu.offer(on: block, links: [Placed(place: link, url: url, text: words, links: self)])
        return block
    }

    @MainActor
    func menu(for url: URL, text: String) -> MenuFlyout {
        let menu = DesignMenus.menu(of: .conversation)
        for item in menuItems(for: url, text: text) { menu.items.append(item) }
        return menu
    }

    @MainActor
    func menuItems(for url: URL, text: String) -> [MenuFlyoutItemBase] {
        var items: [MenuFlyoutItemBase] = []
        var places = ConversationLinkPlaces(taskPlaces: filesAreOnHost ? [.newTab] : [.newTab, .splitView, .sidePanel],
                                            browserPanel: openInPanel)
        if filesAreOnHost { (places.fileElsewhere, places.pageElsewhere, places.copyElsewhere) = (openFile, openHostPage, openCopy) }
        if let openTask {
            places.task = { link, _, place in openTask(link, place) }
        }
        let groups = ConversationLinkMenu.items(for: url, opensLocalFiles: !filesAreOnHost, places: places, workspace: workspace,
                                                runs: WindowsFileExplorer.runs)
        for (index, group) in groups.enumerated() {
            if index > 0 { items.append(MenuFlyoutSeparator()) }
            for item in group {
                items.append(TaskActions.item(ConversationLinkMenu.title(item, for: url)) {
                    perform(item, url: url, text: text, places: places)
                })
            }
        }
        return items
    }

    @MainActor
    private func perform(_ item: ConversationLinkMenu.Item, url: URL, text: String, places: ConversationLinkPlaces) {
        switch item {
        case .open:
            switch ConversationLinkKind(url) {
            case .web where openInPanel != nil: openInPanel?(url)
            case .file: openFile?(url)
            default: open(url)
            }
        case .openInNewTab: place(url, .newTab)
        case .openInSplitView: place(url, .splitView)
        case .openInSidePanel: place(url, .sidePanel)
        case .openInBrowserPanel:
            if filesAreOnHost { openHostPage?(url) }
            else if let page = WorkspaceFileLocation.webPage(url, in: workspace) { openInPanel?(page) }
        case .openInDefaultBrowser: WindowsBrowser.openLink(url)
        case .openInItsApp: if filesAreOnHost { openCopy?(url, .itsApp) } else { WindowsFileExplorer.open(url) }
        case .revealInFinder: if filesAreOnHost { openCopy?(url, .folder) } else { WindowsFileExplorer.reveal(url) }
        case .copyLink: _ = ConversationStyle.copy(ConversationLinkMenu.copiedLink(url, text: text))
        case .copyPath: _ = ConversationStyle.copy(path(url))
        }
    }

    @MainActor
    private func place(_ url: URL, _ place: TaskLinkPlace) {
        if let link = TaskLink(url) { openTask?(link, place) }
    }

    struct Placed {
        let place: Hyperlink
        let url: URL
        let text: String
        let links: ConversationLinks

        @MainActor
        func covers(_ point: WindowsFoundation.Point) -> Bool {
            guard let start = place.contentStart, let end = place.contentEnd else { return false }
            var last: WindowsFoundation.Rect?
            for offset in 0...max(0, end.offset - start.offset) {
                guard let place = try? start.getPositionAtOffset(offset, .forward),
                      let next = try? place.getCharacterRect(.forward) else { continue }
                if let last, abs(last.y - next.y) < 1, point.y >= last.y, point.y <= last.y + last.height,
                   point.x >= min(last.x, next.x), point.x <= max(last.x, next.x) { return true }
                last = next
            }
            return false
        }
    }
}
