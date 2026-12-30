import AppKit
import SwiftUI
import YardletRemote

struct RemoteTaskRail: View {
    let session: SessionRecord
    let projectName: String
    let options: ComposerSessionOptions?
    let outputs: [RemoteOutput]
    var hostName: String? = nil
    var facts: RemoteRailFacts? = nil
    var fallbackAccountName: String? = nil
    var accountChoices: [AccountChoice] = []
    var connectors: ComposerConnectorList? = nil
    var suggestions: [ConversationTaskSuggestion] = []
    var preview: SessionRailPreview? = nil
    var hostActions = SessionRailActions()
    let preferences: SessionRailPreferenceStore
    @Binding var folds: SessionRailFolds
    let choose: (ComposerSessionChoice) -> Void
    let prepareSettings: () async -> Void
    let open: (URL) -> Void
    let openInItsApp: (URL) -> Void
    let revealInFinder: (URL) -> Void

    var body: some View {
        Group {
            if NewDesign.isOn {
                SessionRailInfoView(content: content, preferences: preferences, actions: actions)
            } else {
                SessionRailView(content: content, folds: $folds, preferences: preferences, actions: actions)
            }
        }
            .environment(\.openURL, OpenURLAction { url in
                open(url)
                return .handled
            })
    }

    var content: SessionRailContent {
        var content = RemoteRailProjection.content(session: session, projectName: projectName, options: options,
                                                   outputs: outputs, hostName: hostName, facts: facts, connectors: connectors,
                                                   suggestions: suggestions, fallbackAccountName: fallbackAccountName,
                                                   accountChoices: accountChoices)
        content.preview = preview
        return content
    }

    private var actions: SessionRailActions {
        var actions = hostActions
        actions.onChoose = choose
        actions.onPrepareSettings = prepareSettings
        actions.openURL = { url in
            if url.isFileURL { openInItsApp(url) } else { hostActions.openURL(url) }
        }
        actions.revealInFinder = revealInFinder
        return actions
    }

    nonisolated static func rows(_ outputs: [RemoteOutput]) -> [SessionRailContent.Output] {
        RemoteRailProjection.outputRows(outputs)
    }
}

@MainActor
enum RemoteFileOpening {
    case viewer
    case itsApp
    case finder
}
