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
        .foregroundStyle(.secondaryText)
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
                    .id(ref.hostID)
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
    @State private var viewer = UUID()

    private var taskID: String { ref.taskID.uuidString }

    private var context: RemoteTitleBarContext {
        var context = titleBar
        context.banner = AnyView(RemoteConnectionBanner(model: model, directory: directory))
        context.hostBadge = AnyView(RemoteHostBadge(name: model.name, connection: model.listedConnection))
        return context
    }

    var body: some View {
        let drafts = hosts.drafts(for: model)
        let shell = hosts.shell(for: model.id)
        Group {
            if let conversation = model.conversations[taskID] {
                RemoteTaskView(model: model, conversation: conversation, draft: drafts.draft(for: taskID),
                               editing: Binding(get: { drafts.edits[taskID] }, set: { drafts.edits[taskID] = $0 }),
                               queuedEdit: Binding(get: { drafts.queuedEdits[taskID] }, set: { drafts.queuedEdits[taskID] = $0 }),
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
        .modifier(RemotePresence(model: model, viewer: viewer, followsSelection: false))
        .task(id: ref) { model.showTask(taskID, in: viewer) }
        .onChange(of: model.hasSnapshot) { _, has in
            if has, model.conversations[taskID] == nil { model.openConversation(taskID) }
        }
        .onChange(of: isFocused, initial: true) { _, focused in
            if focused, model.selection.taskID == nil { model.browser.follow(taskID) }
        }
        .onDisappear {
            model.hideTasks(in: viewer)
            drafts.save()
        }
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
            RemoteInlineNotice(text: message)
        }
    }

    private var message: String {
        guard isPaired, let name else { return L10n.string("This computer is no longer paired.") }
        if isMissing { return L10n.format("This task is no longer on %@.", name) }
        return L10n.format("Connecting to %@…", name)
    }
}

private struct RemoteInlineNotice<Above: View>: View {
    let text: String
    let above: Above

    init(text: String, @ViewBuilder above: () -> Above = { EmptyView() }) {
        self.text = text
        self.above = above()
    }

    var body: some View {
        VStack(spacing: 10) {
            above
            Image(systemName: "desktopcomputer")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(.tertiaryText)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondaryText)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RemoteInlineNewTask: View {
    let model: RemoteHostModel
    let directory: RemoteHostDirectory
    let hosts: RemoteInlineHosts
    let onStarted: (RemoteTaskRef) -> Void
    var manageAccounts: () -> Void = {}
    var onOpenEvent: (CalendarEvent) -> Void = { _ in }
    @Environment(\.newTaskHostPicker) private var picker

    var body: some View {
        let drafts = hosts.drafts(for: model)
        VStack(spacing: 0) {
            RemoteConnectionBanner(model: model, directory: directory)
            if model.hasSnapshot, model.newTask != nil {
                RemoteNewTaskView(model: model, draft: drafts.newTask,
                                  chosenProjectID: Binding(get: { drafts.newTaskProjectID },
                                                           set: { drafts.newTaskProjectID = $0 }),
                                  onOpenEvent: onOpenEvent, openTask: open, manageAccounts: manageAccounts)
            } else {
                RemoteInlineNotice(text: model.hasSnapshot
                                   ? L10n.string("Can't start tasks from this computer")
                                   : L10n.format("Connecting to %@…", model.name)) {
                    if let picker { NewTaskHostPicker(context: picker).padding(.bottom, 8) }
                }
            }
        }
        .modifier(RemotePresence(model: model, followsSelection: false))
        .background(RemoteDraftAutosave(draft: drafts.newTask, drafts: drafts))
        .onDisappear { drafts.save() }
    }

    private func open(_ taskID: String) {
        guard let uuid = UUID(uuidString: taskID) else { return }
        onStarted(RemoteTaskRef(hostID: model.id, taskID: uuid))
    }
}

@MainActor
@Observable
final class RemoteTabTitles {
    private(set) var tasks: [RemoteTaskRef: RemoteTabTask] = [:]

    func update(_ next: [RemoteTaskRef: RemoteTabTask]) {
        if next.mapValues(Shown.init) != tasks.mapValues(Shown.init) { tasks = next }
    }

    private struct Shown: Equatable {
        let title: String
        let kind: HarnessKind
        let status: SessionStatus
        let indicator: SidebarTaskStatus?
        let unread: Bool

        init(_ task: RemoteTabTask) {
            title = task.session.title
            kind = task.session.harness
            status = task.session.status
            indicator = task.status
            unread = task.session.hasUnreadUpdate
        }
    }
}

struct RemoteTabTitleFollower: View {
    let refs: Set<RemoteTaskRef>
    let directory: RemoteHostDirectory
    let titles: RemoteTabTitles

    var body: some View {
        Color.clear
            .onChange(of: listed, initial: true) { _, next in titles.update(next) }
    }

    private var listed: [RemoteTaskRef: RemoteTabTask] {
        guard !refs.isEmpty else { return [:] }
        var tasks: [RemoteTaskRef: RemoteTabTask] = [:]
        for hostID in Set(refs.map(\.hostID)) {
            guard let sidebar = directory.sidebarHost(hostID)?.sidebar else { continue }
            for session in sidebar.sessions {
                let ref = RemoteTaskRef(hostID: hostID, taskID: session.id)
                if refs.contains(ref) { tasks[ref] = RemoteTabTask(session, detail: sidebar.details[session.id]) }
            }
        }
        return tasks
    }
}

struct RemoteHostAlerts: View {
    let directory: RemoteHostDirectory

    var body: some View {
        ZStack {
            ForEach(directory.openModels, id: \.id) { model in
                RemoteHostAlertHost(model: model)
            }
        }
    }
}

private struct RemoteHostAlertHost: View {
    let model: RemoteHostModel
    @Environment(\.controlActiveState) private var activeState
    @State private var owns = false

    private var hasRequest: Bool {
        model.renameTask != nil || model.deleteTask != nil || model.accountTask != nil || model.archiveProject != nil
    }

    var body: some View {
        ZStack {
            if owns { Color.clear.modifier(RemoteTaskActionAlerts(model: model)) }
        }
        .onChange(of: hasRequest, initial: true) { _, has in
            owns = has && (owns || activeState == .key && RemoteHostWindow.openWindow(hostID: model.id) == nil)
        }
    }
}
