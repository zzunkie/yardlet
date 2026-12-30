import SwiftUI

struct SessionRailInfoGroupBody: View {
    let group: SessionRailInfoGroup
    let content: SessionRailContent
    let actions: SessionRailActions

    var body: some View {
        switch group {
        case .previews:
            if let preview = content.preview {
                SessionRailPreviewCard(preview: preview, openBrowser: actions.openBrowser).sessionRailInfoInset()
            }
        case .work:
            SessionRailInfoWork(content: content, actions: actions)
        case .running:
            SessionRailInfoRunning(content: content, actions: actions)
        case .outputs:
            SessionRailInfoOutputs(content: content, actions: actions)
        case .suggestions:
            SessionRailLimitedList(items: content.suggestions, limit: 5) { TaskSuggestionRailRow(suggestion: $0) }
                .sessionRailInfoInset()
        case .harness:
            SessionRailInfoHarness(content: content, actions: actions)
        }
    }
}

private struct SessionRailInfoOutputs: View {
    let content: SessionRailContent
    let actions: SessionRailActions
    @Environment(\.openURL) private var openURL

    var body: some View {
        SessionRailInfoLabel(text: SessionRailInfoGroup.outputs.title)
        SessionRailLimitedList(items: content.outputs, limit: 5, moreInset: ParitySpace.s12) { output in
            SessionRailInfoRow(systemName: SessionRailOutputsCard.symbol(output.url), title: output.name,
                               action: { openURL(output.url) }, help: PathRules.written(output.url.path(percentEncoded: false)))
                .contextMenu {
                    Button(L10n.string("Open in its app")) { actions.openURL(output.url) }
                    Button(L10n.string("Show in Finder")) { actions.revealInFinder(output.url) }
                    Button(L10n.string("Copy path")) { FileMenuActions.copyPath(output.url) }
                }
        }
    }
}
