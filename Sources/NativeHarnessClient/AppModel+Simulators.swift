import Foundation
import YardletRemote
import YardletAgentTools

@MainActor
final class TaskWorkspaceSimulatorAttachments: SimulatorAttachmentStore {
    private weak var workspaces: TaskWorkspaceStore?
    private let taskIDs: @MainActor () -> [UUID]

    init(workspaces: TaskWorkspaceStore, taskIDs: @escaping @MainActor () -> [UUID]) {
        self.workspaces = workspaces
        self.taskIDs = taskIDs
    }

    func simulatorAttachments(of task: UUID) -> [UUID: SimulatorDeviceIdentity] {
        workspaces?.simulatorAttachments(of: task) ?? [:]
    }

    func setSimulatorAttachment(_ device: SimulatorDeviceIdentity?, of task: UUID, tab: UUID) {
        guard let workspaces, workspaces.simulatorAttachments(of: task)[tab] != device else { return }
        workspaces.state(for: task).simulators[tab] = device
    }

    func tasksAttaching(_ device: SimulatorDeviceIdentity) -> Set<UUID> {
        guard let workspaces else { return [] }
        return Set(taskIDs().filter { workspaces.simulatorAttachments(of: $0).values.contains(device) })
    }
}

extension AppModel {
    func wireSimulators() {
        simulators.attachmentStore = TaskWorkspaceSimulatorAttachments(
            workspaces: taskWorkspaces, taskIDs: { [weak self] in self?.store.sessions.map(\.id) ?? [] })
        simulators.isTurnRunning = { [weak self] id in self?.isRunning(id) ?? false }
        taskWorkspaces.onSimulatorTabsClose = { [weak self] task, tabs in
            guard let self else { return }
            for tab in tabs { simulatorTools.tabClosed(tab, of: task) }
        }
    }
}

extension AppModel {
    func startSimulators(defaults: UserDefaults = .yardlet) {
        guard simulatorPreferenceObserver == nil else { return }
        nonisolated(unsafe) let watched = defaults
        simulatorPreferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.followSimulatorPreference(defaults: watched) }
        }
        followSimulatorPreference(defaults: defaults)
    }

    func followSimulatorPreference(defaults: UserDefaults = .yardlet) {
        let isOn = SimulatorPreference.isOn(in: defaults)
        guard isOn != followedSimulatorPreference else { return }
        let wasOn = followedSimulatorPreference == true
        followedSimulatorPreference = isOn
        if !isOn {
            endSimulatorScreens()
            simulatorTools.approvals.removeAll()
            simulatorTools.handoffs.removeAll()
            simulatorInstalls.cancelAll()
        }
        Task {
            await simulators.setEnabled(isOn)
            if wasOn, !isOn { await offerToRemoveSimulatorInstalls() }
        }
    }

    func offerToRemoveSimulatorInstalls() async {
        let items = await simulatorInstalls.removableItems()
        guard !items.isEmpty, await askToRemoveSimulatorInstalls(items) else { return }
        let failures = await simulatorInstalls.remove(items)
        if !failures.isEmpty { reportSimulatorRemovalFailures(failures) }
    }
}

extension AppModel: SimulatorToolHandling {
    var simulatorSwitchIsOn: Bool { SimulatorPreference.isOn(in: preferences) }

    var simulatorPlatformIsUsable: Bool { simulators.offersDevices }

    func callSimulatorTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult {
        await simulatorTools.run(tool: name, arguments: arguments, task: callerID)
    }

    func makeSimulatorTools() -> SimulatorAgentTools {
        let tools = SimulatorAgentTools(center: { [unowned self] in simulators }, approvals: SimulatorApprovals())
        tools.askPerson = { [weak self] device, task in await self?.asksToUseSimulator(device, task: task) ?? false }
        tools.taskAsksPerson = { [weak self] task in
            guard let self, let caller = sessionToolCaller(task) else { return true }
            return sessionToolAsksPerson(caller)
        }
        tools.taskTitle = { [weak self] id in self?.store.sessions.first { $0.id == id }?.title }
        tools.showPanel = { [weak self] task, tab in self?.showSimulatorTab(tab, for: task) ?? .notShown }
        tools.panelTabs = { [weak self] task in
            guard let self, store.sessions.contains(where: { $0.id == task }) else { return [] }
            return TaskSurfaceNavigationProjection.simulatorKeys(in: taskWorkspaces.state(for: task).panels)
        }
        tools.lastPersonInput = { [weak self] device in self?.simulators.lastPersonInput(on: device) }
        tools.handoffStarted = { [weak self] task, device, handoff in
            self?.simulatorHandoffStarted(task, device: device, handoff: handoff)
        }
        tools.handoffWaitCeiling = { [weak self] task in self?.handoffWaitCeiling(for: task) ?? .seconds(25 * 60) }
        tools.handoffs.onSettled = { [weak self] notice in
            self?.systemNotificationCenter.removeNotifications(identifiers: [notice])
        }
        return tools
    }

    func simulatorHandoffStarted(_ task: UUID, device: SimulatorDevice, handoff: SimulatorHandoff) {
        guard store.sessions.contains(where: { $0.id == task }) else { return }
        showHandedOverSimulator(of: task)
        let title = store.sessions.first { $0.id == task }?.title ?? ""
        let handoffs = simulatorTools.handoffs, shownReason = RemoteSummary.masked(handoff.reason)
        Task {
            guard (await systemNotificationCenter.authorization()).isDeliverable,
                  handoffs.waiting(for: task)?.id == handoff.id else { return }
            await systemNotificationCenter.post(SystemNotification(
                title: L10n.format("The agent needs you on %@", device.name),
                body: title.isEmpty ? shownReason : "\(title): \(shownReason)",
                identifier: handoff.notice, target: SystemNotificationTarget(sessionID: task, simulator: true)))
            if handoffs.waiting(for: task)?.id != handoff.id {
                systemNotificationCenter.removeNotifications(identifiers: [handoff.notice])
            }
        }
    }

    func showHandedOverSimulator(of task: UUID) {
        let workspace = taskWorkspaces.state(for: task)
        guard let device = simulatorTools.handoffs.handoff(for: task)?.device,
              let tab = simulators.tab(attaching: device, in: task,
                                       preferring: TaskSurfaceNavigationProjection.simulatorKeys(in: workspace.panels))
        else { return }
        workspace.setPanels(TaskSurfaceNavigationProjection.showing(TaskSurfaceNavigationProjection.simulatorTabID(tab),
                                                                    in: workspace.panels))
    }

    func showSimulatorTab(_ tab: UUID, for task: UUID) -> SimulatorPanelShowing {
        guard store.sessions.contains(where: { $0.id == task }) else { return .notShown }
        let workspace = taskWorkspaces.state(for: task)
        let id = TaskSurfaceNavigationProjection.simulatorTabID(tab)
        if let shown = workspace.panels.trailingSurfaceID, shown != id, shown != TaskSurfaceNavigationProjection.launcherID {
            workspace.setPanels(TaskSurfaceNavigationProjection.addingTrailingTab(id, in: workspace.panels))
            return .besidePersonsTab
        }
        workspace.setPanels(TaskSurfaceNavigationProjection.showing(id, in: workspace.panels))
        return .shown
    }

    func asksToUseSimulator(_ device: SimulatorDevice, task: UUID) async -> Bool {
        guard let caller = sessionToolCaller(task) else { return false }
        let request = SimulatorApprovalCard(device: device)
        return await askPerson(title: request.title, detail: request.detail, caller: caller)
    }
}

struct SimulatorApprovalCard: Equatable {
    var title: String
    var detail: String

    init(device: SimulatorDevice) {
        title = switch device.identity.kind {
        case .iOSSimulator: L10n.format("Let this task use the %@ simulator?", device.name)
        case .androidEmulator: L10n.format("Let this task use the %@ emulator?", device.name)
        case .androidDevice: L10n.format("Let this task use %@?", device.name)
        }
        var lines = device.osName.isEmpty ? [] : [device.osName]
        if device.identity.kind.isPhysical {
            lines.append(L10n.string("If real accounts are signed in on it, the agent can send messages or make payments."))
            lines.append(L10n.string("Pictures and text from its screen are sent to the model's provider."))
        }
        lines.append(L10n.string("Allowed for this task only."))
        detail = lines.joined(separator: "\n")
    }
}
