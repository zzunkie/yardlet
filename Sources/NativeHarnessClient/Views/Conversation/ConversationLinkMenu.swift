import AppKit
import SwiftUI

enum ConversationLinkKind: Equatable {
    case task(TaskLink)
    case web
    case file
    case place
    case other

    init(_ url: URL) {
        if let link = TaskLink(url) {
            self = .task(link)
        } else if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            self = .web
        } else if url.scheme == nil && url.path(percentEncoded: false).isEmpty || TaskLink.isConversation(url) {
            self = .place
        } else if url.isFileURL || url.scheme == nil || RemoteConversationFileLink.path(url) != nil {
            self = .file
        } else {
            self = .other
        }
    }
}

enum TaskLinkPlace: Equatable, CaseIterable {
    case newTab
    case splitView
    case sidePanel
}

struct ConversationLinkPlaces: Equatable {
    var task: (@MainActor (TaskLink, URL, TaskLinkPlace) -> Void)?
    var taskPlaces: [TaskLinkPlace] = TaskLinkPlace.allCases
    var browserPanel: (@MainActor (URL) -> Void)?
    var fileElsewhere: (@MainActor (URL) -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        (lhs.task == nil) == (rhs.task == nil) && lhs.taskPlaces == rhs.taskPlaces
            && (lhs.browserPanel == nil) == (rhs.browserPanel == nil)
            && (lhs.fileElsewhere == nil) == (rhs.fileElsewhere == nil)
    }
}

private struct ConversationLinkPlacesKey: EnvironmentKey {
    static let defaultValue = ConversationLinkPlaces()
}

extension EnvironmentValues {
    var conversationLinkPlaces: ConversationLinkPlaces {
        get { self[ConversationLinkPlacesKey.self] }
        set { self[ConversationLinkPlacesKey.self] = newValue }
    }
}

enum ConversationLinkMenu {
    enum Item: Hashable {
        case open
        case openInNewTab
        case openInSplitView
        case openInSidePanel
        case openInBrowserPanel
        case openInDefaultBrowser
        case openInItsApp
        case revealInFinder
        case copyLink
        case copyPath
    }

    static func items(for url: URL, opensLocalFiles: Bool, places: ConversationLinkPlaces, workspace: URL? = nil) -> [[Item]] {
        switch ConversationLinkKind(url) {
        case .task:
            let beside: [Item] = places.task == nil ? [] : places.taskPlaces.map {
                switch $0 {
                case .newTab: .openInNewTab
                case .splitView: .openInSplitView
                case .sidePanel: .openInSidePanel
                }
            }
            return [[.open] + beside, [.copyLink]]
        case .web:
            return [(places.browserPanel == nil ? [] : [.open]) + [.openInDefaultBrowser], [.copyLink]]
        case .file:
            guard opensLocalFiles, RemoteConversationFileLink.path(url) == nil else {
                return places.fileElsewhere == nil ? [[.copyPath]] : [[.open], [.copyPath]]
            }
            let itsApp: [Item] = FileElsewhereButtons.runs(url) ? [] : [.openInItsApp]
            let page: [Item] = places.browserPanel != nil && WorkspaceFileLocation.webPage(url, in: workspace) != nil
                ? [.openInBrowserPanel] : []
            return [[.open] + page + itsApp + [.revealInFinder], [.copyPath]]
        case .place:
            return []
        case .other:
            return [[.copyLink]]
        }
    }

    static func title(_ item: Item, for url: URL) -> String {
        switch item {
        case .open:
            switch ConversationLinkKind(url) {
            case .task: L10n.string("Open task")
            case .web: L10n.string("Open in the browser panel")
            default: L10n.string("Open file")
            }
        case .openInNewTab: L10n.string("Open in New Tab")
        case .openInSplitView: L10n.string("Open in Split View")
        case .openInSidePanel: L10n.string("Open in Side Panel")
        case .openInBrowserPanel: L10n.string("Open in the browser panel")
        case .openInDefaultBrowser: L10n.string("Open in default browser")
        case .openInItsApp: L10n.string("Open in its app")
        case .revealInFinder: L10n.string("Reveal in Finder")
        case .copyLink: L10n.string("Copy link")
        case .copyPath: L10n.string("Copy path")
        }
    }

    @MainActor
    static func perform(_ item: Item, url: URL, text: String?, places: ConversationLinkPlaces, workspace: URL? = nil,
                        open: (URL) -> Void) {
        if RemoteConversationFileLink.path(url) != nil {
            if item == .open { places.fileElsewhere?(url) }
            if item == .copyPath { TranscriptClipboard.copy(copiedPath(url)) }
            return
        }
        switch item {
        case .open:
            if ConversationLinkKind(url) == .web, let browserPanel = places.browserPanel { browserPanel(url) } else { open(url) }
        case .openInNewTab: place(url, .newTab, places)
        case .openInSplitView: place(url, .splitView, places)
        case .openInSidePanel: place(url, .sidePanel, places)
        case .openInBrowserPanel:
            if let page = WorkspaceFileLocation.webPage(url, in: workspace) { places.browserPanel?(page) }
        case .openInDefaultBrowser: OutsideBrowser.open(url)
        case .openInItsApp: NSWorkspace.shared.open(url)
        case .revealInFinder: NSWorkspace.shared.activateFileViewerSelecting([url])
        case .copyLink: TranscriptClipboard.copy(copiedLink(url, text: text))
        case .copyPath: TranscriptClipboard.copy(copiedPath(url))
        }
    }

    static func copiedPath(_ url: URL) -> String {
        RemoteConversationFileLink.path(url) ?? url.path(percentEncoded: false)
    }

    static func copiedLink(_ url: URL, text: String?) -> String {
        guard url.scheme == nil, case .task = ConversationLinkKind(url), let text, !text.isEmpty else { return url.absoluteString }
        let escaped = text.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return "[\(escaped)](\(url.absoluteString))"
    }

    @MainActor
    private static func place(_ url: URL, _ place: TaskLinkPlace, _ places: ConversationLinkPlaces) {
        guard let link = TaskLink(url), let task = places.task else { return }
        task(link, url, place)
    }
}

extension View {
    func conversationLinkMenu(_ url: URL?, text: String? = nil, open: (@MainActor () -> Void)? = nil) -> some View {
        modifier(ConversationLinkMenuModifier(url: url, text: text, open: open))
    }
}

private struct ConversationLinkMenuModifier: ViewModifier {
    let url: URL?
    let text: String?
    let open: (@MainActor () -> Void)?

    func body(content: Content) -> some View {
        if let url {
            content.contextMenu { ConversationLinkMenuItems(url: url, text: text, open: open) }
        } else {
            content
        }
    }
}

private struct ConversationLinkMenuItems: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.conversationLinkPlaces) private var places
    @Environment(\.transcriptOpensLocalFiles) private var opensLocalFiles
    @Environment(\.transcriptWorkspaceURL) private var workspace
    let url: URL
    let text: String?
    let open: (@MainActor () -> Void)?

    var body: some View {
        let groups = ConversationLinkMenu.items(for: url, opensLocalFiles: opensLocalFiles, places: places, workspace: workspace)
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group, id: \.self) { item in
                Button(ConversationLinkMenu.title(item, for: url)) {
                    ConversationLinkMenu.perform(item, url: url, text: text, places: places, workspace: workspace) { url in
                        if let open { open() } else { openURL(url) }
                    }
                }
            }
        }
    }
}
