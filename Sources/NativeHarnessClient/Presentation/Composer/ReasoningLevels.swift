import Foundation

enum IntelligencePickerPage {
    case effort, models

    static func shown(_ chosen: Self?, opensModelList: Bool, hasEffort: Bool) -> Self {
        hasEffort ? chosen ?? (opensModelList ? .models : .effort) : .models
    }
}

struct ReasoningLevels: Equatable {
    let choices: [ProviderCapabilityChoice]
    let defaultChoice: ProviderCapabilityChoice?

    init(_ selector: ProviderCapabilitySelector) {
        choices = ConversationSessionStatusProjection.orderedReasoningChoices(selector.choices).filter { !Self.isDefault($0) }
        defaultChoice = selector.choices.first(where: Self.isDefault)
    }

    static func isDefault(_ choice: ProviderCapabilityChoice) -> Bool {
        choice.value.lowercased() == "default"
    }

    func index(of value: String) -> Int? {
        choices.firstIndex { $0.value == value }
    }

    func isHighest(_ index: Int?) -> Bool {
        choices.count > 2 && index == choices.count - 1
    }

    func value(steppingFrom value: String, by offset: Int) -> String? {
        guard !choices.isEmpty else { return nil }
        let next = index(of: value).map { min(max($0 + offset, 0), choices.count - 1) }
            ?? (offset > 0 ? 0 : choices.count - 1)
        return choices[next].value
    }

    static func nearest(_ x: Double, inset: Double, step: Double, count: Int) -> Int {
        guard count > 1, step > 0 else { return 0 }
        return min(max(Int(((x - inset) / step).rounded()), 0), count - 1)
    }
}
