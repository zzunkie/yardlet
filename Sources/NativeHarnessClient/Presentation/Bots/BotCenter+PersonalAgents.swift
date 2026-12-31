import Foundation

struct BotAgentWindow {
    weak var agents: (any BotCallPersonalAgents)?
    var window: UUID?
}

extension BotCenter {
    var personalAgents: (any BotCallPersonalAgents)? {
        get {
            let live = agentWindows.filter { $0.agents != nil }
            let ranked = live.filter { $0.window == activeWindow } + live.reversed()
            return ranked.first { $0.agents?.botCallConnected == true }?.agents ?? ranked.first?.agents ?? firstAgents
        }
        set {
            if let newValue { useAgents(newValue, in: activeWindow) }
        }
    }

    func useAgents(_ agents: any BotCallPersonalAgents, in window: UUID?) {
        agentWindows.removeAll { $0.agents == nil || $0.agents === agents }
        agentWindows.append(BotAgentWindow(agents: agents, window: window))
        if firstAgents == nil { firstAgents = agents }
    }

    func dropAgents(_ agents: any BotCallPersonalAgents) {
        agentWindows.removeAll { $0.agents == nil || $0.agents === agents }
    }
}
