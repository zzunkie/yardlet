import Foundation

enum HarnessSettingsSection: String, CaseIterable, Identifiable, Sendable {
    case controls
    case skills
    case plugins

    var id: Self { self }

    var title: String {
        switch self {
        case .controls: L10n.string("Controls")
        case .skills: L10n.string("Skills")
        case .plugins: L10n.string("Plugins")
        }
    }
}

enum HarnessSettingsSource: Equatable, Sendable {
    case codex
    case provider

    init(harness: HarnessKind) {
        self = harness == .codex ? .codex : .provider
    }
}

enum HarnessSettingsCommand: Equatable, Sendable {
    case selectCodexMode(CodexCollaborationPreset.ID?)
    case setProviderOption(id: String, value: String)
    case performProviderAction(id: String)
    case fork
    case reviewCodexWorkingTree
    case setSwitch(HarnessSettingsSwitch, enabled: Bool)

    var dismissesSheet: Bool {
        switch self {
        case .fork, .reviewCodexWorkingTree: true
        case .selectCodexMode, .setProviderOption, .performProviderAction, .setSwitch: false
        }
    }
}

enum HarnessSettingsSwitch: Equatable, Sendable {
    case codexSkill(path: String)
    case accountPlugin(id: String)
}

struct HarnessSettingsChoice: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let command: HarnessSettingsCommand
    var startsGroup = false
    var confirmation: ComposerPermissionSlot.Confirmation? = nil
}

struct HarnessSettingsControl: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case selector(currentTitle: String, choices: [HarnessSettingsChoice])
        case action(buttonTitle: String, command: HarnessSettingsCommand)
    }

    let id: String
    let title: String
    let description: String?
    let systemImage: String
    let kind: Kind
}

struct HarnessSettingsListItem: Equatable, Identifiable, Sendable {
    struct SwitchState: Equatable, Sendable {
        let target: HarnessSettingsSwitch
        let isOn: Bool
    }

    struct Badge: Equatable, Sendable {
        enum Tone: Equatable, Sendable {
            case positive
            case neutral
            case warning
        }

        let text: String
        let tone: Tone
    }

    let id: String
    let title: String
    let description: String?
    let detail: String
    let systemImage: String
    let badges: [Badge]
    var switchState: SwitchState? = nil
}

struct HarnessSettingsSheetContent: Equatable, Sendable {
    var controls: [HarnessSettingsControl] = []
    var notes: [String] = []
    var skills: [HarnessSettingsListItem]?
    var plugins: [HarnessSettingsListItem]?
    var errors: [String] = []
    var actionMessage: String?
    var isLoading = false
    var switchNote: String?

    var sections: [HarnessSettingsSection] {
        [.controls] + (skills == nil ? [] : [.skills]) + (plugins == nil ? [] : [.plugins])
    }

    func section(named name: String?) -> HarnessSettingsSection {
        guard let name, let section = HarnessSettingsSection(rawValue: name), sections.contains(section) else {
            return .controls
        }
        return section
    }
}

enum HarnessSettingsSheetProjection {
    static func content(
        source: HarnessSettingsSource,
        codex: CodexCapabilityState,
        provider: ProviderCapabilityState,
        switches: HarnessSwitchState = HarnessSwitchState(),
        canBranch: Bool
    ) -> HarnessSettingsSheetContent {
        switch source {
        case .codex: codexContent(codex, switches: switches, canBranch: canBranch)
        case .provider: providerContent(provider, switches: switches, canBranch: canBranch)
        }
    }

    static func codexContent(
        _ state: CodexCapabilityState, switches: HarnessSwitchState = HarnessSwitchState(), canBranch: Bool
    ) -> HarnessSettingsSheetContent {
        var controls = [codexModeSelector(state)]
        if canBranch { controls.append(forkControl) }
        controls.append(HarnessSettingsControl(
            id: "codex.review",
            title: L10n.string("Review working tree"),
            description: L10n.string("Start Codex review against uncommitted changes."),
            systemImage: "checkmark.bubble",
            kind: .action(buttonTitle: L10n.string("Start review"), command: .reviewCodexWorkingTree)
        ))
        return HarnessSettingsSheetContent(
            controls: controls,
            skills: state.skills.map(skillItem),
            plugins: state.plugins.map(pluginItem),
            errors: state.errors + switches.errors,
            actionMessage: state.actionMessage,
            isLoading: state.isLoading || switches.isLoading,
            switchNote: switchNote(for: switches.reach)
        )
    }

    static func providerContent(
        _ state: ProviderCapabilityState, switches: HarnessSwitchState = HarnessSwitchState(), canBranch: Bool
    ) -> HarnessSettingsSheetContent {
        var controls = state.selectors.map(providerSelector)
        if canBranch { controls.append(forkControl) }
        controls += state.actions.map(providerAction)
        return HarnessSettingsSheetContent(
            controls: controls,
            notes: state.notes,
            plugins: switches.accountPlugins?.map(accountPluginItem),
            errors: state.errors + switches.errors,
            actionMessage: state.actionMessage,
            isLoading: state.isLoading || switches.isLoading,
            switchNote: switches.accountPlugins == nil ? nil : switchNote(for: switches.reach)
        )
    }

    static func switchNote(for reach: HarnessSwitchReach) -> String {
        switch reach {
        case .account: L10n.string("Applies to all tasks on this account, starting with new tasks.")
        case .sharedSettings:
            L10n.string("Applies to all tasks on the accounts that share these settings, starting with new tasks.")
        }
    }

    private static let defaultModeChoiceID = "harness-default"

    private static func codexModeSelector(_ state: CodexCapabilityState) -> HarnessSettingsControl {
        let selected = state.selectedModeID.flatMap { id in state.modes.first { $0.id == id } }
        let presets = state.modes.enumerated().map { index, mode in
            HarnessSettingsChoice(id: mode.id, title: mode.name, command: .selectCodexMode(mode.id),
                                  startsGroup: index == 0)
        }
        return HarnessSettingsControl(
            id: "codex.collaborationMode",
            title: L10n.string("Collaboration mode"),
            description: L10n.string("Choose how the next Codex turn approaches the task."),
            systemImage: "switch.2",
            kind: .selector(
                currentTitle: selected?.name ?? L10n.string("Harness default"),
                choices: [HarnessSettingsChoice(id: defaultModeChoiceID, title: L10n.string("Harness default"),
                                                command: .selectCodexMode(nil))] + presets
            )
        )
    }

    private static let forkControl = HarnessSettingsControl(
        id: "fork",
        title: L10n.string("Fork task"),
        description: L10n.string("Create a new task from this conversation."),
        systemImage: "point.topleft.down.to.point.bottomright.curvepath",
        kind: .action(buttonTitle: L10n.string("Fork"), command: .fork)
    )

    private static func providerSelector(_ selector: ProviderCapabilitySelector) -> HarnessSettingsControl {
        HarnessSettingsControl(
            id: "option.\(selector.id)",
            title: selector.name,
            description: selector.description,
            systemImage: selectorSymbol(for: selector.category),
            kind: .selector(
                currentTitle: ProviderCapabilityAccessibility.selectedChoiceName(for: selector),
                choices: selector.choices.map {
                    HarnessSettingsChoice(id: $0.value, title: $0.name,
                                          command: .setProviderOption(id: selector.id, value: $0.value),
                                          confirmation: confirmation(for: $0.value, in: selector))
                }
            )
        )
    }

    private static func confirmation(for value: String, in selector: ProviderCapabilitySelector)
        -> ComposerPermissionSlot.Confirmation? {
        guard selector.id == ClaudeLaunchOption.permissionMode else { return nil }
        return ComposerSessionOptionsProjection.permissionModeConfirmations[value]
    }

    private static func providerAction(_ action: ProviderCapabilityAction) -> HarnessSettingsControl {
        HarnessSettingsControl(
            id: "action.\(action.id)",
            title: action.title,
            description: ProviderCapabilityAccessibility.actionHint(for: action),
            systemImage: action.systemImage,
            kind: .action(buttonTitle: L10n.string("Run"), command: .performProviderAction(id: action.id))
        )
    }

    static func selectorSymbol(for category: String?) -> String {
        switch category {
        case "model": "cpu"
        case "mode": "switch.2"
        case "thought_level", "model_config": "brain"
        default: "slider.horizontal.3"
        }
    }

    private static func skillItem(_ skill: CodexSkillSummary) -> HarnessSettingsListItem {
        HarnessSettingsListItem(
            id: skill.id,
            title: skill.displayName,
            description: skill.description.isEmpty ? nil : skill.description,
            detail: skill.scope,
            systemImage: "wand.and.stars",
            badges: [],
            switchState: .init(target: .codexSkill(path: skill.path), isOn: skill.enabled)
        )
    }

    private static func accountPluginItem(_ plugin: HarnessAccountPlugin) -> HarnessSettingsListItem {
        HarnessSettingsListItem(
            id: plugin.id,
            title: plugin.name,
            description: plugin.description,
            detail: plugin.marketplace ?? plugin.id,
            systemImage: "puzzlepiece.extension",
            badges: [],
            switchState: .init(target: .accountPlugin(id: plugin.id), isOn: plugin.isEnabled)
        )
    }

    private static func pluginItem(_ plugin: CodexPluginSummary) -> HarnessSettingsListItem {
        HarnessSettingsListItem(
            id: plugin.id,
            title: plugin.displayName,
            description: plugin.description.flatMap { $0.isEmpty ? nil : $0 },
            detail: plugin.marketplace,
            systemImage: "puzzlepiece.extension",
            badges: plugin.statusLabels.map { label in
                switch label {
                case .installed: .init(text: label.text, tone: .positive)
                case .available: .init(text: label.text, tone: .neutral)
                case .disabled: .init(text: label.text, tone: .warning)
                }
            }
        )
    }
}

@MainActor
struct HarnessSettingsActions {
    var loadCodex: () async -> Void
    var loadProvider: () async -> Void
    var selectCodexMode: (CodexCollaborationPreset.ID?) async -> Void
    var setProviderOption: (String, String) async -> Void
    var performProviderAction: (String) async -> Void
    var fork: () async -> Void
    var reviewCodexWorkingTree: () async -> Void
    var loadSwitches: () async -> Void
    var setSwitch: (HarnessSettingsSwitch, Bool) async -> Void
    var dismiss: () -> Void

    func refresh(_ source: HarnessSettingsSource) async {
        switch source {
        case .codex: await loadCodex()
        case .provider: await loadProvider()
        }
        await loadSwitches()
    }

    func open(_ source: HarnessSettingsSource, sourceIsLoaded: Bool) async {
        if sourceIsLoaded { await loadSwitches() } else { await refresh(source) }
    }

    func perform(_ command: HarnessSettingsCommand) {
        if command.dismissesSheet { dismiss() }
        Task { await run(command) }
    }

    func run(_ command: HarnessSettingsCommand) async {
        switch command {
        case let .selectCodexMode(id): await selectCodexMode(id)
        case let .setProviderOption(id, value): await setProviderOption(id, value)
        case let .performProviderAction(id): await performProviderAction(id)
        case .fork: await fork()
        case .reviewCodexWorkingTree: await reviewCodexWorkingTree()
        case let .setSwitch(target, enabled): await setSwitch(target, enabled)
        }
    }
}

extension HarnessSettingsActions {
    init(model: AppModel, session: SessionRecord, dismiss: @escaping () -> Void) {
        self.init(
            loadCodex: { await model.loadCodexCapabilities(for: model.current(session)) },
            loadProvider: { await model.loadProviderCapabilities(for: model.current(session)) },
            selectCodexMode: { await model.selectCodexMode($0, for: model.current(session)) },
            setProviderOption: { await model.setProviderOption($0, value: $1, for: model.current(session)) },
            performProviderAction: { await model.performProviderAction($0, for: model.current(session)) },
            fork: { _ = await model.branch(model.current(session)) },
            reviewCodexWorkingTree: { await model.reviewCodexWorkingTree(model.current(session)) },
            loadSwitches: { await model.loadHarnessSwitches(for: model.current(session)) },
            setSwitch: { await model.setHarnessSwitch($0, enabled: $1, for: model.current(session)) },
            dismiss: dismiss
        )
    }
}

extension AppModel {
    func harnessSettings(for session: SessionRecord) -> HarnessSettingsSheetContent {
        HarnessSettingsSheetProjection.content(
            source: HarnessSettingsSource(harness: session.harness),
            codex: codexCapabilitiesBySessionID[session.id] ?? .empty,
            provider: providerCapabilitiesBySessionID[session.id] ?? .empty,
            switches: harnessSwitchesBySessionID[session.id] ?? HarnessSwitchState(),
            canBranch: canBranch(current(session))
        )
    }

    func current(_ session: SessionRecord) -> SessionRecord {
        store.sessions.first { $0.id == session.id } ?? session
    }

    func hasLoadedHarnessSettings(for session: SessionRecord) -> Bool {
        switch HarnessSettingsSource(harness: session.harness) {
        case .codex: codexCapabilitiesBySessionID[session.id]?.hasListedCapabilities == true
        case .provider: providerCapabilitiesBySessionID[session.id] != nil
        }
    }
}
