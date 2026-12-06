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
    var connectors: ComposerConnectorList? = nil
    var suggestions: [ConversationTaskSuggestion] = []
    var hostActions = SessionRailActions()
    let preferences: SessionRailPreferenceStore
    @Binding var folds: SessionRailFolds
    let choose: (ComposerSessionChoice) -> Void
    let prepareSettings: () async -> Void
    let open: (URL) -> Void
    let openInItsApp: (URL) -> Void
    let revealInFinder: (URL) -> Void

    var body: some View {
        SessionRailView(content: content, folds: $folds, preferences: preferences, actions: actions)
            .environment(\.openURL, OpenURLAction { url in
                open(url)
                return .handled
            })
    }

    var content: SessionRailContent {
        RemoteRailProjection.content(session: session, projectName: projectName, options: options,
                                     outputs: outputs, hostName: hostName, facts: facts, connectors: connectors,
                                     suggestions: suggestions, fallbackAccountName: fallbackAccountName)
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

    static func message(_ failure: RemoteHostFiles.Failure, host: String) -> String {
        switch failure {
        case .notServed: L10n.format("This file opens only on %@.", host)
        case .tooLarge: L10n.format("The file is too large to open from %@.", host)
        case let .unavailable(error): RemoteHostModel.message(for: error, host: host)
        }
    }
}
