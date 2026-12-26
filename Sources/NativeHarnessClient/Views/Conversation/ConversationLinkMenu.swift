import AppKit
import SwiftUI

private struct ConversationLinkPlacesKey: EnvironmentKey {
    static let defaultValue = ConversationLinkPlaces()
}

extension EnvironmentValues {
    var conversationLinkPlaces: ConversationLinkPlaces {
        get { self[ConversationLinkPlacesKey.self] }
        set { self[ConversationLinkPlacesKey.self] = newValue }
    }
}

extension ConversationLinkMenu {
    static func items(for url: URL, opensLocalFiles: Bool, places: ConversationLinkPlaces, workspace: URL? = nil) -> [[Item]] {
        items(for: url, opensLocalFiles: opensLocalFiles, places: places, workspace: workspace, runs: FileElsewhereButtons.runs)
    }

    @MainActor
    static func perform(_ item: Item, url: URL, text: String?, places: ConversationLinkPlaces, workspace: URL? = nil,
                        open: (URL) -> Void) {
        if RemoteConversationFileLink.path(url) != nil {
            if item == .open { places.fileElsewhere?(url) }
            if item == .copyPath { TranscriptClipboard.copy(copiedPath(url)) }
            return
        }
        let url = [.openInItsApp, .revealInFinder, .copyPath].contains(item) ? TranscriptFileReference.placed(url, in: workspace) : url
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
