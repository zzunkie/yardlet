import Foundation
import YardletAgentTools

extension AppModel {
    func startComputerUse(defaults: UserDefaults = .yardlet) {
        guard computerUsePreferenceObserver == nil else { return }
        nonisolated(unsafe) let watched = defaults
        computerUsePreferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.followComputerUsePreference(defaults: watched) }
        }
        followComputerUsePreference(defaults: defaults)
    }

    func followComputerUsePreference(defaults: UserDefaults = .yardlet) {
        let isOn = ComputerUsePreference.isOn(in: defaults)
        guard isOn != followedComputerUsePreference else { return }
        let wasFollowed = followedComputerUsePreference != nil
        followedComputerUsePreference = isOn
        if !isOn, wasFollowed { computerUseTools.turnOff() }
        if wasFollowed { computerUseToolsChanged() }
    }

    func makeComputerUseTools() -> ComputerUseAgentTools {
        let tools = ComputerUseAgentTools()
        tools.isOn = { [weak self] in ComputerUsePreference.isOn(in: self?.preferences ?? .yardlet) }
        tools.askPerson = { [weak self] card, task in
            await self?.askPerson(title: card.title, detail: card.detail, actions: card.actions, callerID: task)
        }
        return tools
    }
}

extension AppModel: ComputerUseToolHandling {
    var computerUseSwitchIsOn: Bool { ComputerUsePreference.isOn(in: preferences) }

    func callComputerUseTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult {
        await computerUseTools.run(tool: name, arguments: arguments, task: callerID)
    }
}
