import Foundation

struct ComposerModelMenu: Equatable {
    var model: ProviderCapabilitySelector?
    var effort: ProviderCapabilitySelector?
    var speed: ProviderCapabilitySelector?
    var canChoose = true

    var isEmpty: Bool { model == nil && effort == nil }

    var title: String {
        let parts = labelParts
        return parts.isEmpty ? L10n.string("Model") : parts.joined(separator: " · ")
    }

    var triggerTitle: String { labelParts.first ?? L10n.string("Model") }

    var triggerDetail: String? {
        let rest = labelParts.dropFirst()
        return rest.isEmpty ? nil : rest.joined(separator: " · ")
    }

    var accessibilityValue: String { labelParts.joined(separator: ", ") }

    private var labelParts: [String] {
        [model.map(ProviderCapabilityAccessibility.selectedChoiceName(for:)),
         effort.map(ProviderCapabilityAccessibility.selectedChoiceName(for:)),
         speedLabel].compactMap { $0 }
    }

    private var speedLabel: String? {
        guard let speed else { return nil }
        if speed.isBinarySpeedSwitch {
            return speed.currentValue == "on" ? speed.name : nil
        }
        guard !speed.currentValue.isEmpty, speed.currentValue != "default", speed.currentValue != "off" else {
            return nil
        }
        return ProviderCapabilityAccessibility.selectedChoiceName(for: speed)
    }

    static func provider(_ selectors: [ProviderCapabilitySelector], speed: ProviderCapabilitySelector?,
                         canChoose: Bool) -> ComposerModelMenu {
        ComposerModelMenu(
            model: selectors.first { ConversationSessionStatusProjection.role(for: $0) == .model },
            effort: selectors.first { ConversationSessionStatusProjection.role(for: $0) == .reasoning },
            speed: speed, canChoose: canChoose)
    }

    static func codex(_ catalog: CodexModelCatalog) -> ComposerModelMenu {
        guard !catalog.models.isEmpty else {
            let model = catalog.selection.map { selection in
                ProviderCapabilitySelector(id: "model", name: L10n.string("Model"), description: nil, category: "model",
                    currentValue: selection.model, choices: [.init(value: selection.model, name: catalog.displayName, description: nil)])
            }
            let effort = catalog.effort.map { effort in
                ProviderCapabilitySelector(id: "reasoningEffort", name: L10n.string("Reasoning effort"), description: nil,
                    category: "thought_level", currentValue: effort,
                    choices: [.init(value: effort, name: CodexReasoningLabel.name(effort), description: nil)])
            }
            return ComposerModelMenu(model: model, effort: effort, speed: nil, canChoose: false)
        }
        return ComposerModelMenu(model: CodexModelMenuProjection.model(catalog),
                                 effort: CodexModelMenuProjection.reasoning(catalog),
                                 speed: CodexModelMenuProjection.speed(catalog), canChoose: true)
    }
}
