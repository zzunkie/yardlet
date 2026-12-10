import Foundation

struct ProviderCapabilityChoice: Codable, Equatable, Identifiable, Sendable {
    let value: String
    let name: String
    let description: String?

    var id: String { value }
}

struct ProviderCapabilitySelector: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let description: String?
    let category: String?
    var currentValue: String
    let choices: [ProviderCapabilityChoice]

    var isBinarySpeedSwitch: Bool {
        choices.count == 2 && choices[0].value == "off" && choices[1].value == "on"
    }
}

struct ProviderCapabilityAction: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let description: String
    let systemImage: String
}

struct ProviderCapabilityState: Equatable, Sendable {
    var selectors: [ProviderCapabilitySelector] = []
    var actions: [ProviderCapabilityAction] = []
    var notes: [String] = []
    var isLoading = false
    var errors: [String] = []
    var actionMessage: String?
    var acceptsImageInput: Bool?
    var acceptsAudioInput: Bool?
    var composerCommands: [ProviderComposerCommand] = []
    var offersModelsBeforeAttach = false
    var mcpServers: [HarnessMCPServerStatus]?
    var offersContextLimit = false
    var contextLimitAppliesLater = false
    var defaultContextLimit: UInt64?

    static let empty = ProviderCapabilityState()
}

protocol ProviderCapabilityProviding: Actor {
    func providerCapabilities(for session: HarnessSessionHandle) async throws
        -> ProviderCapabilityState
    func setProviderOption(
        id: String,
        value: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState
    func performProviderAction(
        id: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState
}

enum ProviderCapabilityActionID {
    static let compact = "compact"
}

enum ProviderCapabilityAccessibility {
    static func selectedChoiceName(for selector: ProviderCapabilitySelector) -> String {
        selector.choices.first { $0.value == selector.currentValue }?.name
            ?? selector.currentValue
    }

    static func actionHint(for action: ProviderCapabilityAction) -> String {
        action.description
    }
}
