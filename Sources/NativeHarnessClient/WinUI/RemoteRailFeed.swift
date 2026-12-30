import Foundation
import Observation
import YardletRemote

@MainActor
final class RemoteRailFeed: RailSource {
    var onRead: (RailFeed.Reading) -> Void = { _ in }
    var suggestions: @MainActor () -> TaskSuggestionActions? = { nil }

    private let pace: RedrawPace
    private static let connectorPauses: [Duration] = [.seconds(1), .seconds(2)]
    private let model: RemoteHostModel
    private let preferences: SessionRailPreferenceStore
    private(set) var taskID: String?
    private var generation = 0
    private var outputsReadFor: String?
    private var connectors: ComposerConnectorList?
    private var connectorReads: Task<Void, Never>?

    init(model: RemoteHostModel, preferences: SessionRailPreferenceStore, isBehind: @escaping @MainActor () -> Bool) {
        self.model = model
        self.preferences = preferences
        pace = RedrawPace(from: RailFeed.shortestPause, to: RailFeed.longestPause, isBehind: isBehind)
    }

    func follow(_ id: SessionRecord.ID?) {
        let next = id.map { id in
            model.tasks.first { RemoteSidebarMirror.sessionID(for: $0.id) == id }?.id ?? id.uuidString
        }
        guard next != taskID else { return }
        taskID = next
        outputsReadFor = nil
        generation += 1
        pace.forget()
        follow(connectors: nil)
        read()
    }

    func read() { pace.draw { readNow() } }

    private func readNow() {
        guard let taskID else { return }
        generation += 1
        let current = generation
        let (reading, outputsOf) = withObservationTracking {
            (make(taskID), outputsMoment(taskID))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.pace.drawSoon { [weak self] in self?.read() }
            }
        }
        if outputsOf != outputsReadFor {
            outputsReadFor = outputsOf
            if outputsOf != nil { model.files.loadOutputs(taskID) }
        }
        guard let reading else { return }
        onRead(reading)
        follow(connectors: reading.content.connectors)
    }

    private func follow(connectors list: ComposerConnectorList?) {
        guard list != connectors else { return }
        connectors = list
        connectorReads?.cancel()
        connectorReads = nil
        guard let list, let taskID, list.rows.contains(where: { $0.state == .pending }) else { return }
        connectorReads = Task { [weak self] in
            for pause in Self.connectorPauses {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled, let self else { return }
                _ = await self.model.readComposerState(taskID)
            }
        }
    }

    private func outputsMoment(_ taskID: String) -> String? {
        guard model.offersTaskFiles, model.isConnected, let task = model.task(taskID) else { return nil }
        return "\(task.attention.rawValue)-\(task.running)-\(task.running ? 0 : task.lastActivityAt)"
    }

    private func make(_ taskID: String) -> RailFeed.Reading? {
        let id = RemoteSidebarMirror.sessionID(for: taskID)
        guard let session = model.sidebar.sessions.first(where: { $0.id == id }) else { return nil }
        let options = model.railComposerOptions(taskID) ?? ComposerSessionOptions(
            harnessName: session.harness.displayName, input: HarnessComposerInputPolicy(harness: session.harness),
            submission: .providerInput)
        var content = RemoteRailProjection.content(
            session: session,
            projectName: model.projects.first { $0.id == session.projectID?.uuidString }?.name ?? L10n.string("Chats"),
            options: options, outputs: model.offersTaskFiles ? model.files.outputs[taskID] ?? [] : [], hostName: model.name,
            facts: model.taskRailFacts[taskID], connectors: model.composerStates[taskID]?.connectorList,
            suggestions: model.conversations[taskID]?.openSuggestions ?? [],
            fallbackAccountName: model.task(taskID)?.accountName,
            accountChoices: model.hostAccountChoices(session.harness))
        if var changes = content.changes {
            model.showAsked(in: &changes, of: taskID)
            content.changes = changes
        }
        content.preview = model.railBrowser(taskID)
        let offers = suggestions()
        var progress: [String: TaskSuggestionStore.Progress] = [:]
        for suggestion in content.suggestions { progress[suggestion.id] = offers?.progress(suggestion.id) }
        return RailFeed.Reading(session: session, options: options, content: content, preferences: preferences.preferences,
                                isAttached: model.looksConnected, suggestionProgress: progress,
                                stopping: stopping(in: content, of: taskID),
                                modelNames: HarnessModelNames(harness: session.harness))
    }

    private func stopping(in content: SessionRailContent, of taskID: String) -> Set<String> {
        var ids = Set((content.agents?.agents ?? []).filter { model.isStoppingRailAgent($0, in: taskID) }.map(\.controlKey))
        for row in content.backgroundTasks?.rows ?? []
        where model.isRunningRailAction("stopBackground", targetID: row.activity.id, in: taskID) { ids.insert(row.id) }
        let stopsAll = model.isRunningRailAction("stopAllTerminals", in: taskID)
        for terminal in content.backgroundTerminals
        where stopsAll || model.isRunningRailAction("stopTerminal", targetID: terminal.processID, in: taskID) {
            ids.insert(terminal.id)
        }
        return ids
    }
}
