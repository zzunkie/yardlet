import Foundation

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
    var pageElsewhere: (@MainActor (URL) -> Void)?
    var copyElsewhere: (@MainActor (URL, HostFileOpening.Place) -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        (lhs.task == nil) == (rhs.task == nil) && lhs.taskPlaces == rhs.taskPlaces
            && (lhs.browserPanel == nil) == (rhs.browserPanel == nil)
            && (lhs.fileElsewhere == nil) == (rhs.fileElsewhere == nil)
            && (lhs.pageElsewhere == nil) == (rhs.pageElsewhere == nil)
            && (lhs.copyElsewhere == nil) == (rhs.copyElsewhere == nil)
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

    static func items(for url: URL, opensLocalFiles: Bool, places: ConversationLinkPlaces, workspace: URL? = nil,
                      runs: (URL) -> Bool) -> [[Item]] {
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
                guard places.fileElsewhere != nil else { return [[.copyPath]] }
                let isPage = places.pageElsewhere != nil && RemoteFileReference.pagePath(url) != nil
                let path = places.copyElsewhere == nil ? nil : RemoteFileReference.location(url)?.relativePath
                let copies: [Item] = path.map { HostFileOpening.places(of: $0, runs: runs) }?.map {
                    $0 == .itsApp ? .openInItsApp : .revealInFinder
                } ?? []
                return [(isPage ? [.open, .openInBrowserPanel] : [.open]) + copies, [.copyPath]]
            }
            guard WorkspaceFileLocation.isHere(url, from: [workspace].compactMap { $0 }) else { return [[.copyPath]] }
            let itsApp: [Item] = runs(TranscriptFileReference.placed(url, in: workspace)) ? [] : [.openInItsApp]
            let page: [Item] = places.browserPanel != nil && WorkspaceFileLocation.webPage(url, in: workspace) != nil
                ? [.openInBrowserPanel] : []
            return [[.open] + page + itsApp + [.revealInFinder], [.copyPath]]
        case .place:
            return []
        case .other:
            return [[.copyLink]]
        }
    }

#if os(Windows)
    private static var revealTitle: String { L10n.string("Show in File Explorer") }
#else
    private static var revealTitle: String { L10n.string("Reveal in Finder") }
#endif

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
        case .revealInFinder: revealTitle
        case .copyLink: L10n.string("Copy link")
        case .copyPath: L10n.string("Copy path")
        }
    }

    static func copiedPath(_ url: URL) -> String {
        RemoteConversationFileLink.path(url)
            ?? (PathRules.current.isWindows ? PathRules.current.nativePath(of: url)
                : PathRules.written(url.path(percentEncoded: false)))
    }

    static func copiedLink(_ url: URL, text: String?) -> String {
        guard url.scheme == nil, case .task = ConversationLinkKind(url), let text, !text.isEmpty else { return url.absoluteString }
        let escaped = text.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return "[\(escaped)](\(url.absoluteString))"
    }
}
