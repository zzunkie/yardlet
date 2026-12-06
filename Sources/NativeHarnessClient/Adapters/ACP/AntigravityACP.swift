import Foundation

enum AntigravityTransport {
    static let acpMinimum = "1.4.11"

    static func isTooOld(_ version: String?) -> Bool {
        guard let version, let parsed = HarnessRuntimeVersion(version),
              let minimum = HarnessRuntimeVersion(acpMinimum) else { return false }
        return !parsed.isAtLeast(minimum)
    }

    static func updateMessage(version: String) -> String {
        L10n.format("Antigravity CLI %1$@ is older than Yardlet supports. Update it to %2$@ or later in Settings › CLI Updates or with agy update.",
                    version, acpMinimum)
    }
}

enum AntigravityACPOptions {
    static let effortConfigID = "thought_level"
    static let sessionModeConfigID = "mode"

    struct ConfigValue: Equatable, Sendable {
        let id: String
        let value: String
    }

    enum Step: Equatable, Sendable {
        case send([ConfigValue])
        case permission(String, sessionMode: String?)
        case none
    }

    static func step(id: String, value: String, selectors: [ProviderCapabilitySelector],
                     models: [ProviderCapabilityChoice]) throws -> Step {
        switch id {
        case AntigravityPermissionMode.optionID, StructuredHeadlessOptionID.executionMode:
            let wanted = AntigravityPermissionMode.sessionMode(for: value)
            let mode = offers(sessionModeConfigID, wanted, in: selectors) ? wanted : AntigravityPermissionMode.standard
            guard selectors.first(where: { $0.id == sessionModeConfigID })?.currentValue != mode,
                  offers(sessionModeConfigID, mode, in: selectors) else {
                return .permission(value, sessionMode: nil)
            }
            return .permission(value, sessionMode: mode)
        case StructuredHeadlessOptionID.agent, StructuredHeadlessOptionID.sandbox, StructuredHeadlessOptionID.reviewPolicy,
             sessionModeConfigID:
            return .none
        case StructuredHeadlessOptionID.reasoningEffort:
            guard value != "default", offers(effortConfigID, value, in: selectors) else { return .none }
            return .send([ConfigValue(id: effortConfigID, value: value)])
        case StructuredHeadlessOptionID.model:
            guard value != "default", !value.isEmpty else { return .none }
            if offers("model", value, in: selectors) { return .send([ConfigValue(id: "model", value: value)]) }
            let catalog = AntigravityModelCatalog(choices: models)
            if let entry = catalog.model(for: value), offers("model", entry.id, in: selectors) {
                var steps = [ConfigValue(id: "model", value: entry.id)]
                if let effort = catalog.effort(carriedBy: value) { steps.append(ConfigValue(id: effortConfigID, value: effort)) }
                return .send(steps)
            }
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.format("Antigravity CLI does not offer %@ to Yardlet", value))
        default:
            return .send([ConfigValue(id: id, value: value)])
        }
    }

    static func project(_ state: ProviderCapabilityState, permissionMode: String?) -> ProviderCapabilityState {
        var state = state
        let modes = state.selectors.first { $0.id == sessionModeConfigID }
        let current = permissionMode == AntigravityPermissionMode.bypass || permissionMode == AntigravityPermissionMode.plan
            ? permissionMode
            : modes?.currentValue == AntigravityPermissionMode.plan ? AntigravityPermissionMode.standard : modes?.currentValue
        state.selectors = state.selectors.map { selector in
            guard selector.id == effortConfigID else { return selector }
            return ProviderCapabilitySelector(
                id: StructuredHeadlessOptionID.reasoningEffort, name: selector.name, description: selector.description,
                category: selector.category, currentValue: selector.currentValue, choices: selector.choices)
        }
        state.selectors.removeAll { [AntigravityPermissionMode.optionID, sessionModeConfigID].contains($0.id) }
        state.selectors.append(AntigravityPermissionMode.askingSelector(current: current, offered: modes?.choices ?? []))
        return state
    }

    static func catalog(from models: [ProviderCapabilityChoice]) -> [HarnessModelOption]? {
        guard !models.isEmpty else { return nil }
        return AntigravityModelCatalog(choices: models).models.map {
            HarnessModelOption(value: $0.id, name: $0.name, effortLevels: $0.efforts.map(\.value))
        }
    }

    static func availableModels(in result: JSONValue) -> [ProviderCapabilityChoice] {
        (result["models"]?["availableModels"]?.arrayValue ?? []).compactMap { model in
            guard let id = model["modelId"]?.stringValue else { return nil }
            return ProviderCapabilityChoice(value: id, name: model["name"]?.stringValue ?? id, description: nil)
        }
    }

    static func isPrintModePlaceholder(_ providerSessionID: String, localSessionID: UUID) -> Bool {
        providerSessionID == localSessionID.uuidString.lowercased()
    }

    private static func offers(_ id: String, _ value: String, in selectors: [ProviderCapabilitySelector]) -> Bool {
        selectors.first { $0.id == id }?.choices.contains { $0.value == value } == true
    }
}

enum AntigravityPermissionMode {
    static let optionID = "permissionMode"
    static let standard = "default"
    static let acceptEdits = "accept-edits"
    static let plan = "plan"
    static let auto = "auto"
    static let bypass = "bypass"

    static func saved(in options: [String: String]) -> String? {
        options[optionID] ?? options[StructuredHeadlessOptionID.executionMode]
    }

    static func displayName(_ value: String) -> String? {
        switch value {
        case standard: L10n.string("Default")
        case acceptEdits: L10n.string("Accept edits")
        case plan: L10n.string("Plan")
        case auto: L10n.string("Auto")
        case bypass: L10n.string("Bypass permissions")
        default: nil
        }
    }

    static func isElevated(_ value: String?) -> Bool { value == bypass }

    static func freedom(_ mode: String?) -> Int {
        switch mode {
        case plan: ClaudePermissionMode.freedom(ClaudePermissionMode.plan)
        case acceptEdits: ClaudePermissionMode.freedom(ClaudePermissionMode.acceptEdits)
        case auto: ClaudePermissionMode.freedom(ClaudePermissionMode.auto)
        case bypass: ClaudePermissionMode.freedom(ClaudePermissionMode.bypassPermissions)
        default: ClaudePermissionMode.freedom(nil)
        }
    }

    static func sessionMode(for permission: String) -> String {
        permission == bypass || permission == plan ? standard : permission
    }

    static func askingSelector(current: String?, offered: [ProviderCapabilityChoice]) -> ProviderCapabilitySelector {
        var values = [standard]
        for choice in offered where ![standard, plan, bypass].contains(choice.value) && !values.contains(choice.value) {
            values.append(choice.value)
        }
        if let current, current != bypass, !values.contains(current), displayName(current) != nil {
            values.append(current)
        }
        values.append(bypass)
        return ProviderCapabilitySelector(
            id: optionID,
            name: L10n.string("Permission mode"),
            description: L10n.string("Antigravity asks before actions that need approval. Bypass permissions approves every request without asking."),
            category: "mode",
            currentValue: current.flatMap { values.contains($0) ? $0 : nil } ?? standard,
            choices: values.map { value in
                ProviderCapabilityChoice(
                    value: value, name: displayName(value) ?? offered.first { $0.value == value }?.name ?? value,
                    description: nil)
            })
    }
}

enum AntigravityDetachedSelectors {
    static func model(options: [String: String]) -> [ProviderCapabilitySelector] {
        let saved = options[StructuredHeadlessOptionID.model].flatMap { $0 == "default" ? nil : $0 }
        let defaultChoice = ProviderCapabilityChoice(value: "default", name: L10n.string("Default"), description: nil)
        var selectors = [ProviderCapabilitySelector(
            id: StructuredHeadlessOptionID.model, name: L10n.string("Model"), description: nil, category: "model",
            currentValue: saved ?? "default",
            choices: [defaultChoice] + (saved.map { [ProviderCapabilityChoice(value: $0, name: $0, description: nil)] } ?? []))]
        if saved != nil, let effort = options[StructuredHeadlessOptionID.reasoningEffort], effort != "default" {
            selectors.append(ProviderCapabilitySelector(
                id: StructuredHeadlessOptionID.reasoningEffort, name: L10n.string("Reasoning effort"), description: nil,
                category: "thought_level", currentValue: effort,
                choices: [defaultChoice, ProviderCapabilityChoice(value: effort, name: effort, description: nil)]))
        }
        return selectors
    }
}

struct AntigravityModelCatalog: Equatable, Sendable {
    struct Effort: Equatable, Sendable {
        let value: String
        let modelID: String
    }

    struct Model: Equatable, Sendable {
        let id: String
        let name: String
        let efforts: [Effort]
    }

    static let effortLevels = ["low", "medium", "high", "xhigh", "max"]

    let models: [Model]

    init(models: [Model]) { self.models = models }

    init(choices: [ProviderCapabilityChoice]) {
        var groups: [String: [(effort: String, choice: ProviderCapabilityChoice)]] = [:]
        for choice in choices {
            guard let (base, effort) = Self.split(choice.value) else { continue }
            groups[base, default: []].append((effort, choice))
        }
        var models: [Model] = []
        var placed: Set<String> = []
        for choice in choices {
            let split = Self.split(choice.value)
            if let (base, _) = split, let variants = groups[base], variants.count > 1 {
                guard placed.insert(base).inserted else { continue }
                let efforts = variants.sorted {
                    (Self.effortLevels.firstIndex(of: $0.effort) ?? 0) < (Self.effortLevels.firstIndex(of: $1.effort) ?? 0)
                }.map { Effort(value: $0.effort, modelID: $0.choice.value) }
                models.append(Model(id: base, name: Self.baseName(choice.name, effort: variants.first { $0.choice == choice }?.effort),
                                    efforts: efforts))
            } else if groups[choice.value].map({ $0.count > 1 }) != true, placed.insert(choice.value).inserted {
                models.append(Model(id: choice.value, name: choice.name, efforts: []))
            }
        }
        self.models = models
    }

    func model(for value: String?) -> Model? {
        guard let value else { return nil }
        return models.first { $0.id == value } ?? models.first { $0.efforts.contains { $0.modelID == value } }
    }

    func effort(carriedBy value: String?) -> String? {
        model(for: value)?.efforts.first { $0.modelID == value }?.value
    }

    private static func split(_ id: String) -> (base: String, effort: String)? {
        for level in effortLevels where id.hasSuffix("-\(level)") {
            let base = String(id.dropLast(level.count + 1))
            return base.isEmpty ? nil : (base, level)
        }
        return nil
    }

    private static func baseName(_ name: String, effort: String?) -> String {
        guard let effort, name.hasSuffix(")"), let open = name.lastIndex(of: "(") else { return name }
        let inner = name[name.index(after: open)..<name.index(before: name.endIndex)]
        guard inner.lowercased() == effort else { return name }
        return name[..<open].trimmingCharacters(in: .whitespaces)
    }
}

enum AntigravityNotice {
    static func words(in chunk: String) -> String? {
        guard chunk.unicodeScalars.starts(with: "\n\u{26A0} ".unicodeScalars) else { return nil }
        let words = chunk.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty || words.contains(where: \.isNewline) ? nil : words
    }

    static func isRetry(_ words: String) -> Bool {
        words.range(of: "(attempt ", options: .caseInsensitive) != nil
    }
}

enum AntigravityPlanLimit {
    static func limit(inNotice text: String, receivedAt: Date) -> HarnessRateLimit? {
        guard let words = AntigravityNotice.words(in: text), !AntigravityNotice.isRetry(words),
              words.range(of: "quota", options: .caseInsensitive) != nil else { return nil }
        return HarnessRateLimit(status: .rejected, resetsAt: resetDelay(in: words).map(receivedAt.addingTimeInterval),
                                message: words)
    }

    static func resetDelay(in words: String) -> TimeInterval? {
        guard let match = words.firstMatch(of: /(?i)resets? (?:in|after) ((?:\d+(?:\.\d+)?(?:ms|h|m|s))+)/) else {
            return nil
        }
        var seconds = 0.0
        for part in match.1.matches(of: /(\d+(?:\.\d+)?)(ms|h|m|s)/) {
            guard let value = Double(part.1) else { return nil }
            switch part.2 {
            case "h": seconds += value * 3600
            case "m": seconds += value * 60
            case "s": seconds += value
            default: break
            }
        }
        return seconds > 0 ? seconds : nil
    }
}
