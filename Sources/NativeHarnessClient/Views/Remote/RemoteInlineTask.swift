import SwiftUI
import YardletRemote

@MainActor
final class RemoteInlineHosts {
    private var drafts: [String: RemoteComposerDrafts] = [:]
    private var shells: [String: RemoteHostShell] = [:]

    func drafts(for model: RemoteHostModel) -> RemoteComposerDrafts {
        if let kept = drafts[model.id] { return kept }
        let made = RemoteComposerDrafts()
        made.restore(from: model.cacheFolder)
        drafts[model.id] = made
        return made
    }

    func shell(for hostID: String) -> RemoteHostShell {
        if let kept = shells[hostID] { return kept }
        let made = RemoteHostShell()
        shells[hostID] = made
        return made
    }

    func saveDrafts() {
        for kept in drafts.values { kept.save() }
    }

    func forget(_ hostID: String) {
        drafts.removeValue(forKey: hostID)?.save()
        shells[hostID] = nil
    }
}

struct RemoteHostBadge: View {
    let name: String
    let connection: DesktopHostConnectionState
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 4) {
            Text(name)
                .lineLimit(1)
                .truncationMode(.tail)
            Circle()
                .fill(connection.dotColor)
                .frame(width: 6 * interfaceScale, height: 6 * interfaceScale)
        }
        .font(.parity(.caption, scale: interfaceScale))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .help(L10n.format("%@ · %@", name, connection.title))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.format("On %@, %@", name, connection.title))
    }
}

struct RemoteInlineTaskView: View {
    let ref: RemoteTaskRef
    let directory: RemoteHostDirectory
    let hosts: RemoteInlineHosts
    let titleBar: RemoteTitleBarContext
    var isFocused = true

    var body: some View {
        Group {
            if let model = directory.liveModel(ref.hostID) {
                RemoteInlineTaskContent(ref: ref, model: model, directory: directory, hosts: hosts,
                                        titleBar: titleBar, isFocused: isFocused)
            } else {
                RemoteInlineWaiting(name: directory.host(ref.hostID)?.name, titleBar: titleBar,
                                    isPaired: directory.host(ref.hostID) != nil)
            }
        }
        .task(id: ref.hostID) {
            if directory.liveModel(ref.hostID) == nil, directory.host(ref.hostID) != nil {
                _ = directory.model(for: ref.hostID)
            }
        }
    }
}

private struct RemoteInlineTaskContent: View {
    let ref: RemoteTaskRef
    let model: RemoteHostModel
    let directory: RemoteHostDirectory
    let hosts: RemoteInlineHosts
    let titleBar: RemoteTitleBarContext
    let isFocused: Bool

    private var taskID: String { ref.taskID.uuidString }

    private var context: RemoteTitleBarContext {
        var context = titleBar
        context.banner = AnyView(RemoteConnectionBanner(model: model, directory: directory))
        context.hostBadge = AnyView(RemoteHostBadge(name: model.name, connection: DesktopHostConnectionState(model.connection)))
        return context
    }

    var body: some View {
        let drafts = hosts.drafts(for: model)
        let shell = hosts.shell(for: model.id)
        Group {
            if let conversation = model.conversations[taskID] {
                RemoteTaskView(model: model, conversation: conversation, draft: drafts.draft(for: taskID),
                               editing: Binding(get: { drafts.edits[taskID] }, set: { drafts.edits[taskID] = $0 }),
                               titleBar: context, find: drafts.find(for: taskID),
                               readingPosition: drafts.readingPosition(for: taskID),
                               renderState: drafts.renderState(for: taskID),
                               showsRail: Binding(get: { shell.showsRail(taskID) }, set: { shell.setShowsRail($0, for: taskID) }),
                               railFolds: Binding(get: { shell.railFolds }, set: { shell.railFolds = $0 }),
                               railPreferences: shell.railPreferences,
                               panels: Binding(get: { shell.panels[taskID] ?? .init() }, set: { shell.panels[taskID] = $0 }),
                               layout: Binding(get: { shell.workspaceLayout }, set: { shell.workspaceLayout = $0 }),
                               review: Binding(get: { shell.reviews[taskID] ?? .init() }, set: { shell.reviews[taskID] = $0 }))
                    .id(ref)
                    .onAppear { shell.noteRailShown(taskID) }
                    .background(RemoteDraftAutosave(draft: drafts.draft(for: taskID), drafts: drafts))
            } else {
                RemoteInlineWaiting(name: model.name, titleBar: context, isPaired: true,
                                    isMissing: model.hasSnapshot && model.isConnected && model.task(taskID) == nil)
            }
        }
        .modifier(RemoteTaskActionAlerts(model: model))
        .modifier(RemotePresence(model: model))
        .onChange(of: isFocused, initial: true) { _, focused in
            if focused { model.select(.task(taskID)) }
        }
        .onChange(of: model.hasSnapshot) { _, has in
            if has, isFocused, model.conversations[taskID] == nil { model.select(.task(taskID)) }
        }
        .onDisappear { drafts.save() }
    }
}

private struct RemoteInlineWaiting: View {
    let name: String?
    let titleBar: RemoteTitleBarContext
    let isPaired: Bool
    var isMissing = false

    var body: some View {
        let header = titleBar.areaHeader {
            if let badge = titleBar.hostBadge { badge }
            if titleBar.pane == nil, titleBar.tabs == nil {
                WindowDragRegion().frame(maxWidth: .infinity)
            } else {
                Spacer(minLength: 8)
            }
        }
        VStack(spacing: 0) {
            header.content.frame(height: header.height)
            titleBar.banner
            VStack(spacing: 10) {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(.tertiary)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var message: String {
        guard isPaired, let name else { return L10n.string("This computer is no longer paired.") }
        if isMissing { return L10n.format("This task is no longer on %@.", name) }
        return L10n.format("Connecting to %@…", name)
    }
}

struct RemoteInlineNewTask: View {
    let model: RemoteHostModel
    let directory: RemoteHostDirectory
    let hosts: RemoteInlineHosts
    let onStarted: (RemoteTaskRef) -> Void

    var body: some View {
        let drafts = hosts.drafts(for: model)
        VStack(spacing: 0) {
            RemoteConnectionBanner(model: model, directory: directory)
            if model.hasSnapshot, model.newTask != nil {
                RemoteNewTaskView(model: model, draft: drafts.newTask,
                                  chosenProjectID: Binding(get: { drafts.newTaskProjectID },
                                                           set: { drafts.newTaskProjectID = $0 }))
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(.tertiary)
                    Text(L10n.format("Connecting to %@…", model.name))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .modifier(RemotePresence(model: model))
        .background(RemoteDraftAutosave(draft: drafts.newTask, drafts: drafts))
        .onAppear { model.select(.newTask) }
        .onChange(of: model.selection) { old, selection in
            guard case .newTask = old, case let .task(id) = selection, let uuid = UUID(uuidString: id) else { return }
            onStarted(RemoteTaskRef(hostID: model.id, taskID: uuid))
        }
        .onDisappear { drafts.save() }
    }
}
