import Foundation
import YardletRemote

struct ModelPickerCombination: Hashable, Sendable {
    let harness: HarnessKind
    let model: String
    var effort: String?

    static func saved(in options: [String: String], harness: HarnessKind) -> Self? {
        let model: String?, effort: String?
        switch harness {
        case .codex:
            let selection = CodexModelSelection.restored(from: options)
            model = selection?.model
            effort = selection?.reasoningEffort
        case .claudeCode:
            model = options[ClaudeLaunchOption.model]
            effort = options[ClaudeLaunchOption.effort]
        default:
            model = options[StructuredHeadlessOptionID.model]
            effort = options[StructuredHeadlessOptionID.reasoningEffort]
        }
        guard let model, !model.isEmpty, model != "default" else { return nil }
        return Self(harness: harness, model: model, effort: effort.flatMap { $0.isEmpty || $0 == "default" ? nil : $0 })
    }

    static func recent(from sessions: [SessionRecord], harness: HarnessKind?, limit: Int = 3) -> [Self] {
        var found: [Self] = []
        for session in sessions.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            guard harness == nil || session.harness == harness,
                  let saved = saved(in: session.providerOptions, harness: session.harness),
                  !found.contains(saved) else { continue }
            found.append(saved)
            if found.count == limit { break }
        }
        return found
    }
}

struct ModelPickerLayout: Equatable {
    struct Recent: Equatable, Identifiable {
        var id: Int { index }
        let index: Int
        let combination: ModelPickerCombination
        let modelName: String
        let effortName: String?
        let isCurrent: Bool
        var key: String { HostWords.recentModelKey(index + 1) }
    }

    struct Limit: Equatable, Identifiable {
        var id: String { name }
        let name: String
        let remaining: UsageLimitRemaining
        var text: String { "\(name) \(remaining.text)" }
        var isWarning: Bool { remaining.isLow }
    }

    struct HarnessRow: Equatable, Identifiable {
        var id: HarnessKind { harness }
        let harness: HarnessKind
        let limits: [Limit]
        let isSelected: Bool
        var note: String? = nil
        var isNow = false
        var isEnabled = true
        var lines: Int { note == nil ? limits.count : 1 }
        var height: CGFloat { lines == 0 ? 38 : 32 + 16 * CGFloat(lines) }
    }

    struct Row: Equatable, Identifiable {
        var id: String { value }
        let value: String
        let name: String
        let detail: String?
        let isSelected: Bool
    }

    struct Choices: Equatable {
        let selectorID: String
        let name: String
        let rows: [Row]
        var current: String? { rows.first(where: \.isSelected)?.value }
    }

    enum ModelArea: Equatable {
        case rows
        case loading
        case startsWithDefault
        case unavailable
    }

    static let searchThreshold = 8

    var harness: HarnessKind
    var recents: [Recent] = []
    var harnesses: [HarnessRow] = []
    var models: Choices?
    var effort: Choices?
    var speed: Choices?
    var speedSwitch: Bool = false
    var area: ModelArea = .rows

    var showsHarnesses: Bool { !harnesses.isEmpty }
    var showsSearch: Bool { area == .rows && (models?.rows.count ?? 0) > Self.searchThreshold }
    var showsBottom: Bool { effort != nil || speed != nil }

    static func make(harness: HarnessKind, isNewTask: Bool, menu: ComposerModelMenu?, isLoading: Bool,
                     harnesses: [HarnessKind], usage: [HarnessKind: [AccountUsageMetric]],
                     recents: [ModelPickerCombination],
                     modelName: (HarnessKind, String) -> String? = { _, _ in nil },
                     switching: [HarnessSwitchChoice]? = nil, canFix: Bool = true) -> ModelPickerLayout {
        var layout = ModelPickerLayout(harness: harness)
        let choosable = menu.flatMap { $0.canChoose && !$0.isEmpty ? $0 : nil }
        layout.models = choosable?.model.map(choices)
        layout.effort = choosable?.effort.flatMap { $0.choices.isEmpty ? nil : choices($0) }
        layout.speed = choosable?.speed.map(choices)
        layout.speedSwitch = choosable?.speed?.isBinarySpeedSwitch == true
        if choosable == nil {
            layout.area = isLoading ? .loading : isNewTask ? .startsWithDefault : .unavailable
        } else if layout.models?.rows.isEmpty != false {
            layout.area = isNewTask ? .startsWithDefault : .unavailable
        }
        if isNewTask {
            layout.harnesses = harnesses.map { kind in
                HarnessRow(harness: kind, limits: limits(usage[kind] ?? []), isSelected: kind == harness)
            }
        } else if let switching {
            layout.harnesses = switching.map { choice in
                HarnessRow(harness: choice.harness, limits: choice.limits, isSelected: choice.harness == harness,
                           note: choice.note, isNow: choice.isNow && choice.harness != harness,
                           isEnabled: canFix || choice.blocker == nil)
            }
        }
        let current = ModelPickerCombination(harness: harness, model: layout.models?.current ?? "",
                                             effort: layout.effort?.current)
        let shown = isNewTask ? recents : recents.filter { $0.harness == harness }
        if shown.count >= (isNewTask ? 1 : 2) {
            layout.recents = shown.prefix(3).enumerated().map { index, combination in
                let name = combination.harness == harness
                    ? layout.models?.rows.first { $0.value == combination.model }?.name : nil
                return Recent(index: index, combination: combination,
                              modelName: name ?? modelName(combination.harness, combination.model) ?? combination.model,
                              effortName: combination.effort.map { effort in
                                  layout.effort?.rows.first { $0.value == effort }?.name ?? CodexReasoningLabel.name(effort)
                              },
                              isCurrent: combination == current)
            }
        }
        return layout
    }

    func models(matching search: String) -> [Row] {
        let rows = models?.rows ?? []
        let words = search.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return rows }
        return rows.filter { $0.name.localizedCaseInsensitiveContains(words) || $0.value.localizedCaseInsensitiveContains(words) }
    }

    func middleHeight(matching search: String, managesHarnesses: Bool, maximum: CGFloat, scale: CGFloat) -> CGFloat {
        let column: CGFloat = harnesses.reduce(16) { $0 + $1.height + 2 } + (managesHarnesses ? 36 : 0)
        let rows = area == .rows ? models(matching: search) : []
        let list: CGFloat = rows.reduce(16) { $0 + ($1.detail == nil ? DesignPickerMetrics.row : DesignPickerMetrics.detailRow) + 2 }
            + (showsSearch ? 44 : 0)
        let natural = max(showsHarnesses ? column : 0, area == .rows ? list : 92)
        return min(natural, maximum) * scale
    }

    static func step(_ choices: Choices?, among rows: [Row]? = nil, from start: String? = nil, by offset: Int) -> String? {
        guard let choices else { return nil }
        let rows = rows ?? choices.rows
        guard !rows.isEmpty else { return nil }
        guard let index = rows.firstIndex(where: { $0.value == (start ?? choices.current) }) else {
            return (offset > 0 ? rows.first : rows.last)?.value
        }
        let next = index + offset
        return rows.indices.contains(next) ? rows[next].value : nil
    }

    static func limits(_ metrics: [AccountUsageMetric]) -> [Limit] {
        MenuBarMenuProjection.summaryMetrics(metrics).compactMap { entry in
            entry.metric.remaining.map { Limit(name: entry.name, remaining: $0) }
        }
    }

    private static func choices(_ selector: ProviderCapabilitySelector) -> Choices {
        Choices(selectorID: selector.id, name: selector.name, rows: selector.choices.map { choice in
            Row(value: choice.value, name: choice.name, detail: choice.description.flatMap { $0.isEmpty ? nil : $0 },
                isSelected: choice.value == selector.currentValue)
        })
    }
}

extension ModelPickerLayout {
    static func choices(applying combination: ModelPickerCombination, menu: ComposerModelMenu,
                        apply: ComposerApplyPath) -> [ComposerSessionChoice] {
        if case let .codexModel(catalog) = apply {
            return [.codexModel(CodexModelSelection(model: combination.model, reasoningEffort: combination.effort,
                                                    serviceTier: catalog.selection?.serviceTier))]
        }
        let effortID = menu.effort?.id
            ?? (combination.harness == .claudeCode ? ClaudeLaunchOption.effort : StructuredHeadlessOptionID.reasoningEffort)
        let model = apply.choice(id: menu.model?.id ?? StructuredHeadlessOptionID.model, value: combination.model)
        let effort = combination.effort.flatMap { apply.choice(id: effortID, value: $0) }
        return [model, effort].compactMap { $0 }
    }
}
