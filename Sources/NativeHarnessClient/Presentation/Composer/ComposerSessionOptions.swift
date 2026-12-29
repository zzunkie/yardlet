import Foundation

struct ComposerSessionOptions: Equatable {
    var harnessName: String
    var input: HarnessComposerInputPolicy
    var bashMode = false
    var submission: ComposerSubmissionPath
    var draftRetention: ComposerDraftRetention = .none
    var followUp: ComposerFollowUpOptions?
    var commands: ComposerCommandOptions?
    var refreshesStatusOnAttach = false

    var mode: ComposerModeSlot?
    var permission: ComposerPermissionSlot?
    var skills: ComposerSkillsSlot?
    var isLoadingSettings = false
    var settingsError: String?
    var contextUsage: HarnessProtocolUsage?
    var usageBreakdowns: [ComposerUsageBreakdown] = []
    var reportsContextWindow = false
    var compact: ComposerCompactPath?
    var contextLimit: ComposerContextLimitSlot?
    var model: ComposerModelSlot?
    var connectors: ComposerConnectorsSlot?

    var placeholder: String { L10n.format("Ask %@…", harnessName) }

    func withUsage(of other: Self) -> Self {
        var options = self
        options.contextUsage = other.contextUsage
        options.usageBreakdowns = other.usageBreakdowns
        return options
    }
}

enum ComposerCompactPath: Equatable, Sendable {
    case providerCommand(String)
    case codexCommand
}

struct ComposerContextLimitSlot: Equatable {
    var selector: ProviderCapabilitySelector
    var note: String?

    static func claude(saved: String?, defaultLimit: UInt64?, appliesLater: Bool) -> Self {
        let limits = ClaudeLaunchOption.contextLimits.map {
            ProviderCapabilityChoice(value: String($0), name: ComposerContextSummary.tokenText($0), description: nil)
        }
        let defaultName = defaultLimit.map { L10n.format("Default (%@)", ComposerContextSummary.tokenText($0)) }
            ?? L10n.string("Default (Claude Code)")
        return ComposerContextLimitSlot(
            selector: ProviderCapabilitySelector(
                id: ClaudeLaunchOption.contextLimit, name: L10n.string("Context limit"),
                description: L10n.string("Claude Code compacts this task before its context reaches this size. Default follows Settings › General."),
                category: "contextLimit",
                currentValue: saved ?? ClaudeLaunchOption.defaultContextLimit,
                choices: [ProviderCapabilityChoice(value: ClaudeLaunchOption.defaultContextLimit,
                                                   name: defaultName, description: nil)] + limits),
            note: appliesLater ? L10n.string("Claude Code applies this setting the next time the task starts") : nil)
    }
}

enum ComposerSessionChoice: Equatable, Sendable {
    case codexModel(CodexModelSelection)
    case codexRunLocation(CodexRunLocation)
    case providerOption(id: String, value: String)
}

enum ComposerApplyPath: Equatable {
    case codexModel(CodexModelCatalog)
    case codexRunLocation
    case providerOption

    func choice(id: String, value: String) -> ComposerSessionChoice? {
        switch self {
        case let .codexModel(catalog):
            CodexModelMenuProjection.selection(id: id, value: value, catalog: catalog).map { .codexModel($0) }
        case .codexRunLocation:
            CodexRunLocation(rawValue: value).map { .codexRunLocation($0) }
        case .providerOption:
            .providerOption(id: id, value: value)
        }
    }
}

enum ComposerSubmissionPath: Equatable, Sendable {
    case codexDraft
    case providerInput
}

enum ComposerDraftRetention: Equatable, Sendable {
    case codexBuiltinCommands
    case claudeChatReset
    case none

    init(harness: HarnessKind) {
        self = harness == .codex ? .codexBuiltinCommands : harness == .claudeCode ? .claudeChatReset : .none
    }

    func keepsDraft(afterSending text: String) -> Bool {
        switch self {
        case .codexBuiltinCommands: CodexComposerCommands.isBuiltin(text)
        case .claudeChatReset: ClaudeComposerCommands.isResetCandidate(text)
        case .none: false
        }
    }
}

struct ComposerFollowUpOptions: Equatable, Sendable {
    typealias Policy = FollowUpPolicy

    var policy: Policy
    var delivery: ComposerSubmissionPath

    func runningPlaceholder(preferred: FollowUpMode, keys: SendShortcut) -> String {
        policy.runningPlaceholder(preferred: preferred, keys: keys)
    }

    func returnHint(preferred: FollowUpMode, keys: SendShortcut) -> String {
        policy.returnHint(preferred: preferred, keys: keys)
    }

    func alternateAction(preferred: FollowUpMode, canSteer: Bool) -> CodexComposerAction? {
        guard policy.steers else { return nil }
        return Self.alternateAction(preferred: preferred, canSteer: canSteer)
    }

    static func alternateAction(preferred: FollowUpMode, canSteer: Bool) -> CodexComposerAction? {
        let other = preferred.other
        return other == .steer && !canSteer ? nil : other.action
    }
}

struct ComposerQueueChip: Equatable, Sendable {
    let icon: String
    let status: String
    let help: String?
    let send: Send?
    let stopAndSend: String?
    let showsStopAndSendInline: Bool
    let removeLabel: String
    let canMoveUp: Bool
    let canMoveDown: Bool

    init(
        icon: String,
        status: String,
        help: String?,
        send: Send?,
        stopAndSend: String?,
        showsStopAndSendInline: Bool = false,
        removeLabel: String,
        canMoveUp: Bool,
        canMoveDown: Bool
    ) {
        self.icon = icon
        self.status = status
        self.help = help
        self.send = send
        self.stopAndSend = stopAndSend
        self.showsStopAndSendInline = showsStopAndSendInline
        self.removeLabel = removeLabel
        self.canMoveUp = canMoveUp
        self.canMoveDown = canMoveDown
    }

    struct Send: Equatable, Sendable {
        let label: String
        let icon: String
        let help: String
    }

    static func make(policy: FollowUpPolicy, queue: [QueuedFollowUp], at index: Int,
                     canSend: Bool) -> ComposerQueueChip {
        let item = queue[index]
        let movable = { (other: Int) in
            queue.indices.contains(other)
                && (policy.canReorderSent || (item.state != .sent && queue[other].state != .sent))
        }
        let stopAndSend = canSend ? policy.stopAndSendLabel : nil
        if policy.holdsSentMessages, item.state == .sent {
            return ComposerQueueChip(
                icon: "checkmark.circle", status: policy.heldStatus, help: policy.heldStatus, send: nil,
                stopAndSend: stopAndSend, removeLabel: policy.removeLabel, canMoveUp: false, canMoveDown: false)
        }
        if item.state == .failed {
            return ComposerQueueChip(
                icon: "exclamationmark.circle", status: L10n.string("Failed"),
                help: item.failureMessage, send: nil, stopAndSend: nil,
                removeLabel: policy.removeLabel, canMoveUp: movable(index - 1), canMoveDown: movable(index + 1))
        }
        return ComposerQueueChip(
            icon: "clock", status: policy.pendingHelp, help: policy.pendingHelp,
            send: canSend ? policy.sendLabel.map {
                Send(label: $0, icon: "arrow.turn.up.right", help: policy.sendHelp ?? $0)
            } : nil,
            stopAndSend: stopAndSend,
            showsStopAndSendInline: !policy.steers && stopAndSend != nil,
            removeLabel: policy.removeLabel, canMoveUp: movable(index - 1), canMoveDown: movable(index + 1))
    }
}

struct ComposerCommandOptions: Equatable {
    enum Source: Equatable {
        case codexCatalog
        case provider([ProviderComposerCommand])
    }

    enum Selection: Equatable, Sendable {
        case runCodexCommand
        case insert
    }

    enum Preparation: Equatable, Sendable {
        case codexCommands
        case providerSettings
    }

    var source: Source
    var selection: Selection
    var preparation: Preparation
    var error: String?
    var preparesWhenListOpens = false
    var readsGitRepository = false
    var readsCatalogWhenTypedDetached = false
    var harnessSettingsCommands: [ComposerHarnessSettingsCommand] = []

    func harnessSettingsSection(for text: String) -> HarnessSettingsSection? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.first == "/" else { return nil }
        let name = String(text.dropFirst())
        return harnessSettingsCommands.first { $0.answers(name) }?.section
    }
}

struct ComposerHarnessSettingsCommand: Equatable {
    let command: ProviderComposerCommand
    let section: HarnessSettingsSection

    func answers(_ name: String) -> Bool {
        command.name == name || (command.aliases ?? []).contains(name)
    }
}

enum ComposerModeSlot: Equatable {
    case planIndicator
    case selector(ProviderCapabilitySelector, canChoose: Bool, apply: ComposerApplyPath)
}

struct ComposerPermissionSlot: Equatable {
    struct Confirmation: Equatable, Sendable {
        let title: String
        let message: String
        let confirm: String
    }

    struct Explanation: Equatable, Sendable {
        let text: String
        let icon: String
    }

    var title: String
    var selector: ProviderCapabilitySelector?
    var confirmations: [String: Confirmation] = [:]
    var canChoose: Bool
    var preparesBeforeOpening = false
    var apply: ComposerApplyPath
    var isElevated = false
    var hasPendingRequest = false
    var appliesNextTurn = false
    var explanation: Explanation?
    var accessibilityHint: String
    var help: String?

    var showsChoices: Bool { (selector?.choices.count ?? 0) > 1 }
}

struct ComposerSkillsSlot: Equatable {
    var skills: [CodexSkillSummary]
}

struct ComposerModelSlot: Equatable {
    var menu: ComposerModelMenu
    var apply: ComposerApplyPath
}

enum ComposerSessionOptionsProjection {
    static func make(
        harness: HarnessKind,
        session: SessionRecord?,
        codexCapabilities: CodexCapabilityState = .empty,
        providerCapabilities: ProviderCapabilityState?,
        providerUsage: HarnessProtocolUsage?,
        codexTokenUsage: CodexThreadTokenUsage? = nil,
        entries: [TranscriptEntry] = [],
        isAttached: Bool,
        antigravitySteers: Bool = AntigravityLiveSteer.isEnabled()
    ) -> ComposerSessionOptions {
        let input = HarnessComposerInputPolicy(harness: harness,
                                               negotiatedImageInput: providerCapabilities?.acceptsImageInput,
                                               negotiatedAudioInput: providerCapabilities?.acceptsAudioInput)
        if harness == .codex {
            return codex(codexCapabilities, tokenUsage: codexTokenUsage, input: input, harness: harness)
        }
        var options = ComposerSessionOptions(harnessName: harness.displayName, input: input,
                                             submission: .providerInput)
        let policy = FollowUpPolicy(harness: harness, antigravitySteers: antigravitySteers) ?? .afterTurn
        options.followUp = ComposerFollowUpOptions(policy: policy == .antigravity ? policy : .afterTurn,
                                                   delivery: .providerInput)
        if harness == .claudeCode {
            options.bashMode = true
            options.draftRetention = ComposerDraftRetention(harness: harness)
            options.followUp = ComposerFollowUpOptions(policy: .claudeCode, delivery: .providerInput)
            let commands = providerCapabilities?.composerCommands ?? []
            options.commands = ComposerCommandOptions(
                source: .provider(commands), selection: .insert,
                preparation: .providerSettings, error: providerCapabilities?.errors.first,
                readsCatalogWhenTypedDetached: true,
                harnessSettingsCommands: ClaudeComposerCommands.pluginManager(given: commands).map {
                    [ComposerHarnessSettingsCommand(command: $0, section: .plugins)]
                } ?? [])
        }
        options.contextUsage = providerUsage
        options.usageBreakdowns = ComposerUsageBreakdown.provider(providerUsage)
        if harness == .claudeCode {
            options.reportsContextWindow = true
            options.compact = .providerCommand("/compact")
        }
        options.connectors = connectorsSlot(harness: harness, servers: providerCapabilities?.mcpServers)
        guard let session else { return options }
        options.refreshesStatusOnAttach = true
        if providerCapabilities?.offersContextLimit == true {
            options.contextLimit = .claude(saved: session.providerOptions[ClaudeLaunchOption.contextLimit],
                                           defaultLimit: providerCapabilities?.defaultContextLimit,
                                           appliesLater: providerCapabilities?.contextLimitAppliesLater == true)
        }
        let selectors = ConversationSessionStatusProjection.inlineSelectors(from: providerCapabilities)
        func selector(_ role: ConversationSessionControlRole) -> ProviderCapabilitySelector? {
            selectors.first { ConversationSessionStatusProjection.role(for: $0) == role }
        }
        if let mode = selector(.mode) {
            options.mode = .selector(mode, canChoose: isAttached, apply: .providerOption)
        }
        options.permission = providerPermission(
            selector(.permission), harness: harness, session: session,
            pendingRequestCount: ConversationSessionStatusProjection.pendingPermissionCount(in: entries),
            isAttached: isAttached)
        options.isLoadingSettings = providerCapabilities?.isLoading == true
        options.settingsError = providerCapabilities?.errors.first
        let menu = ComposerModelMenu.provider(
            selectors, speed: providerCapabilities?.selectors.first { $0.id == "fastMode" },
            canChoose: isAttached || providerCapabilities?.offersModelsBeforeAttach == true)
        if !menu.isEmpty { options.model = ComposerModelSlot(menu: menu, apply: .providerOption) }
        return options
    }

    private static func codex(_ capabilities: CodexCapabilityState, tokenUsage: CodexThreadTokenUsage?,
                              input: HarnessComposerInputPolicy, harness: HarnessKind) -> ComposerSessionOptions {
        var options = ComposerSessionOptions(harnessName: harness.displayName, input: input, submission: .codexDraft,
                                             draftRetention: ComposerDraftRetention(harness: harness))
        options.followUp = ComposerFollowUpOptions(policy: .codex, delivery: .codexDraft)
        options.commands = ComposerCommandOptions(source: .codexCatalog, selection: .runCodexCommand,
                                                  preparation: .codexCommands, preparesWhenListOpens: true,
                                                  readsGitRepository: true)
        options.refreshesStatusOnAttach = true
        if capabilities.modes.first(where: { $0.id == capabilities.selectedModeID })?.mode == "plan" {
            options.mode = .planIndicator
        }
        options.permission = codexPermission(capabilities.selectedRunLocation, config: capabilities.permissionConfig)
        let skills = capabilities.skills.filter(\.enabled)
        if !skills.isEmpty { options.skills = ComposerSkillsSlot(skills: skills) }
        options.contextUsage = codexContextUsage(tokenUsage)
        options.usageBreakdowns = ComposerUsageBreakdown.codex(tokenUsage)
        options.reportsContextWindow = true
        options.compact = .codexCommand
        options.connectors = connectorsSlot(harness: harness, servers: capabilities.mcpServers)
        options.model = ComposerModelSlot(menu: .codex(capabilities.modelCatalog),
                                          apply: .codexModel(capabilities.modelCatalog))
        return options
    }

    private static func connectorsSlot(harness: HarnessKind, servers: [HarnessMCPServerStatus]?) -> ComposerConnectorsSlot? {
        let route = AgentToolInjectionRoute.route(for: harness)
        let carries = route != nil
        guard carries || servers != nil else { return nil }
        return ComposerConnectorsSlot(sessionServers: servers, carriesYardletConnectors: carries,
                                      toolListFollowsNextTurn: carries && route == .claudeMCPConfig)
    }

    static func codexPermission(_ location: CodexRunLocation, config: CodexPermissionConfig) -> ComposerPermissionSlot {
        ComposerPermissionSlot(
            title: location.shortName,
            selector: ProviderCapabilitySelector(
                id: NewTaskModelProjection.codexPermissionID, name: L10n.string("Permissions"), description: nil,
                category: "permission",
                currentValue: location.rawValue,
                choices: CodexRunLocation.menu(current: location, config: config).map {
                    .init(value: $0.rawValue, name: $0.displayName, description: $0.choiceDescription)
                }),
            confirmations: [
                CodexRunLocation.dangerFullAccess.rawValue: .init(
                    title: L10n.string("Turn on full access?"),
                    message: L10n.string("Codex will be able to run commands, use the internet, and create and edit files anywhere on this computer without your permission. This comes with risks like loss or exposure of sensitive data and prompt injection."),
                    confirm: L10n.string("Confirm")),
                CodexRunLocation.custom.rawValue: .init(
                    title: L10n.string("Use custom permissions?"),
                    message: L10n.string("Codex will follow the permissions in config.toml, which may allow running commands, using the internet, or editing files without asking."),
                    confirm: L10n.string("Confirm"))
            ],
            canChoose: true, apply: .codexRunLocation, isElevated: location.isElevated, appliesNextTurn: true,
            accessibilityHint: L10n.string("Change permissions"))
    }

    private static func providerPermission(
        _ liveSelector: ProviderCapabilitySelector?, harness: HarnessKind, session: SessionRecord,
        pendingRequestCount: Int, isAttached: Bool
    ) -> ComposerPermissionSlot? {
        let hasPending = session.status == .waitingForApproval || pendingRequestCount > 0
        let supportsRequests = ConversationSessionStatusProjection.supportsPermissionRequests(harness)
        var selector = liveSelector
        if selector == nil, harness == .claudeCode {
            selector = claudeModeSelector(current: session.providerOptions[ClaudeLaunchOption.permissionMode])
        }
        if selector == nil, harness == .antigravityCLI {
            selector = AntigravityPermissionMode.askingSelector(current: antigravitySavedPermissionMode(session), offered: [])
        }
        guard selector != nil || hasPending || supportsRequests else { return nil }
        let title: String
        if let selector {
            title = ProviderCapabilityAccessibility.selectedChoiceName(for: selector)
        } else {
            title = supportsRequests || hasPending ? L10n.string("On request") : L10n.string("Unavailable")
        }
        let choiceCount = selector?.choices.count ?? 0
        var slot = ComposerPermissionSlot(
            title: title, selector: selector,
            confirmations: permissionConfirmations(for: harness, selector: selector),
            canChoose: isAttached,
            preparesBeforeOpening: !isAttached && choiceCount > 1, apply: .providerOption,
            isElevated: selector.map(isElevated) ?? false,
            hasPendingRequest: hasPending,
            accessibilityHint: L10n.string("Show permission details"), help: L10n.string("Show permission details"))
        if choiceCount <= 1 {
            let icon = hasPending ? "hand.raised.fill" : supportsRequests ? "hand.raised" : "info.circle"
            let text = if hasPending {
                L10n.string("Review the pending request card to approve or deny this action.")
            } else if selector != nil {
                L10n.string("The active runtime exposes only this permission policy.")
            } else if supportsRequests {
                L10n.string("Protected actions ask before they run. Approve or deny them from the request card.")
            } else {
                L10n.string("This harness does not expose permission controls for this session.")
            }
            slot.explanation = .init(text: text, icon: icon)
        }
        return slot
    }

    private static func isElevated(_ selector: ProviderCapabilitySelector) -> Bool {
        ConversationSessionStatusProjection.isElevatedPermission(ProviderCapabilityAccessibility.selectedChoiceName(for: selector))
            || ClaudePermissionMode.isElevated(selector.currentValue)
            || (selector.id == AntigravityPermissionMode.optionID && AntigravityPermissionMode.isElevated(selector.currentValue))
    }

    static func antigravitySavedPermissionMode(_ session: SessionRecord) -> String? {
        AntigravityPermissionMode.saved(in: session.providerOptions)
    }

    private static func claudeModeSelector(current: String?) -> ProviderCapabilitySelector {
        ProviderCapabilitySelector(
            id: ClaudeLaunchOption.permissionMode, name: L10n.string("Permission mode"),
            description: L10n.string("Controls how Claude Code asks before using tools."), category: "mode",
            currentValue: current.flatMap { ClaudePermissionMode.selectable.contains($0) ? $0 : nil }
                ?? ClaudePermissionMode.manual,
            choices: ClaudePermissionMode.selectable.compactMap { mode in
                ClaudePermissionMode.displayName(mode).map { ProviderCapabilityChoice(value: mode, name: $0, description: nil) }
            })
    }

    static var claudePermissionConfirmations: [String: ComposerPermissionSlot.Confirmation] {
        [ClaudePermissionMode.bypassPermissions: .init(
            title: L10n.string("Bypass permission checks?"),
            message: L10n.string("Claude Code will change files and run commands without asking."),
            confirm: L10n.string("Use bypass permissions"))]
    }

    static var antigravityPermissionConfirmations: [String: ComposerPermissionSlot.Confirmation] {
        [AntigravityPermissionMode.bypass: .init(
            title: L10n.string("Bypass permission checks?"),
            message: L10n.string("Antigravity will change files and run commands without asking."),
            confirm: L10n.string("Use bypass permissions"))]
    }

    static func permissionConfirmations(for harness: HarnessKind) -> [String: ComposerPermissionSlot.Confirmation] {
        switch harness {
        case .claudeCode: claudePermissionConfirmations
        case .antigravityCLI: antigravityPermissionConfirmations
        default: [:]
        }
    }

    static func permissionConfirmations(for harness: HarnessKind,
                                        selector: ProviderCapabilitySelector?) -> [String: ComposerPermissionSlot.Confirmation] {
        let known = permissionConfirmations(for: harness)
        guard known.isEmpty, let selector else { return known }
        let widest = selector.choices.filter { ConversationSessionStatusProjection.isElevatedPermission($0.name) }
        return Dictionary(widest.map { choice in
            (choice.value, ComposerPermissionSlot.Confirmation(
                title: L10n.string("Bypass permission checks?"),
                message: L10n.format("%@ will change files and run commands without asking.", harness.displayName),
                confirm: L10n.format("Use “%@”", choice.name)))
        }, uniquingKeysWith: { first, _ in first })
    }

    static var permissionModeConfirmations: [String: ComposerPermissionSlot.Confirmation] {
        claudePermissionConfirmations.merging(antigravityPermissionConfirmations) { claude, _ in claude }
    }

    static func codexContextUsage(_ usage: CodexThreadTokenUsage?) -> HarnessProtocolUsage? {
        guard let usage, usage.last.totalTokens >= 0 else { return nil }
        let window = usage.modelContextWindow.flatMap { $0 > 0 ? $0 : nil }
        return HarnessProtocolUsage(inputTokens: nil, cachedInputTokens: nil, outputTokens: nil, reasoningTokens: nil,
            totalCostUSD: nil, contextWindowTokens: window.map(UInt64.init),
            contextUsedTokens: window.map { UInt64(min(usage.last.totalTokens, $0)) }, extensionValues: [:])
    }
}

struct ComposerUsageBreakdown: Equatable, Sendable {
    struct Count: Equatable, Sendable {
        let label: String
        let tokens: UInt64
    }

    let title: String
    var total: UInt64?
    var counts: [Count]
    var cacheHitFraction: Double? = nil

    static func provider(_ usage: HarnessProtocolUsage?) -> [ComposerUsageBreakdown] {
        guard let usage, usage.inputTokens != nil || usage.cachedInputTokens != nil || usage.outputTokens != nil
            || usage.reasoningTokens != nil || usage.totalCostUSD != nil else { return [] }
        let counts: [(String, UInt64?)] = [
            ("Input", usage.inputTokens), ("Cached input", usage.cachedInputTokens),
            ("Output", usage.outputTokens), ("Reasoning", usage.reasoningTokens)
        ]
        return [ComposerUsageBreakdown(
            title: L10n.string("Usage"),
            total: ConversationSessionStatusProjection.totalUsageTokens(usage),
            counts: counts.compactMap { label, tokens in tokens.map { Count(label: L10n.string(label), tokens: $0) } }
        )]
    }

    static func codex(_ usage: CodexThreadTokenUsage?) -> [ComposerUsageBreakdown] {
        guard let usage else { return [] }
        func breakdown(_ title: String, _ value: CodexTokenUsageBreakdown) -> ComposerUsageBreakdown {
            let counts: [(String, Int64)] = [
                ("Input", value.inputTokens), ("Cached input", value.cachedInputTokens),
                ("Cache write", value.cacheWriteInputTokens), ("Output", value.outputTokens),
                ("Reasoning", value.reasoningOutputTokens)
            ]
            return ComposerUsageBreakdown(
                title: L10n.string(title), total: UInt64(max(0, value.totalTokens)),
                counts: counts.map { Count(label: L10n.string($0.0), tokens: UInt64(max(0, $0.1))) },
                cacheHitFraction: value.cacheHitFraction
            )
        }
        return [breakdown("Last turn", usage.last), breakdown("Cumulative", usage.total)]
    }
}

struct ComposerWiring: Equatable, Sendable {
    enum SettingsSource: Equatable, Sendable {
        case codexModels
        case providerCapabilities
    }

    var submission: ComposerSubmissionPath
    var followUpQueue: FollowUpPolicy?
    var settings: SettingsSource
    var runsCodexCommands: Bool
    var runsShellCommands: Bool
}

extension ComposerSessionOptionsProjection {
    static func wiring(for harness: HarnessKind) -> ComposerWiring {
        let followUpQueue = FollowUpPolicy(harness: harness)
        if harness == .codex {
            return ComposerWiring(submission: .codexDraft, followUpQueue: followUpQueue, settings: .codexModels,
                                  runsCodexCommands: true, runsShellCommands: false)
        }
        return ComposerWiring(submission: .providerInput, followUpQueue: followUpQueue, settings: .providerCapabilities,
                              runsCodexCommands: false, runsShellCommands: harness == .claudeCode)
    }
}

extension ComposerSessionOptionsProjection {
    @MainActor
    static func newTask(harness: HarnessKind, choice: NewTaskModelChoice?, catalogs: HarnessModelCatalogStore?,
                        connection: ProviderConnection?, workspaceURL: URL?) -> ComposerSessionOptions {
        var options = ComposerSessionOptions(harnessName: harness.displayName,
                                             input: HarnessComposerInputPolicy(harness: harness),
                                             submission: harness == .codex ? .codexDraft : .providerInput)
        if let catalogs, let menu = NewTaskModelProjection.menu(harness: harness, choice: choice, catalogs: catalogs,
                                                                connection: connection, workspaceURL: workspaceURL) {
            options.model = ComposerModelSlot(menu: menu, apply: .providerOption)
        }
        if harness == .claudeCode {
            options.commands = ComposerCommandOptions(source: .provider([]), selection: .insert,
                                                      preparation: .providerSettings)
            options.permission = claudeLaunchPermission(choice?.permissionMode)
        }
        if harness == .antigravityCLI {
            options.permission = antigravityLaunchPermission(choice?.permissionMode, offered: catalogs?.antigravityModes ?? [])
        }
        if harness == .codex {
            let config = catalogs?.defaults(for: .codex, connection: connection, workspaceURL: workspaceURL)?
                .codexPermissions ?? CodexPermissionConfig()
            options.permission = codexPermission(choice?.codexRunLocation ?? .askForApproval, config: config)
        }
        return options
    }

    private static func antigravityLaunchPermission(_ chosen: String?,
                                                    offered: [ProviderCapabilityChoice]) -> ComposerPermissionSlot {
        let selector = AntigravityPermissionMode.askingSelector(current: chosen, offered: offered)
        return ComposerPermissionSlot(
            title: ProviderCapabilityAccessibility.selectedChoiceName(for: selector), selector: selector,
            confirmations: antigravityPermissionConfirmations, canChoose: true, apply: .providerOption,
            isElevated: isElevated(selector),
            accessibilityHint: L10n.string("Show permission details"), help: L10n.string("Show permission details"))
    }

    private static func claudeLaunchPermission(_ chosen: String?) -> ComposerPermissionSlot {
        let selector = claudeModeSelector(current: chosen)
        return ComposerPermissionSlot(
            title: ProviderCapabilityAccessibility.selectedChoiceName(for: selector), selector: selector,
            confirmations: claudePermissionConfirmations, canChoose: true, apply: .providerOption,
            isElevated: isElevated(selector),
            accessibilityHint: L10n.string("Show permission details"), help: L10n.string("Show permission details"))
    }
}

@MainActor
enum NewTaskModelProjection {
    static func menu(harness: HarnessKind, choice: NewTaskModelChoice?, catalogs: HarnessModelCatalogStore,
                     connection: ProviderConnection?, workspaceURL: URL?) -> ComposerModelMenu? {
        switch harness {
        case .claudeCode:
            let catalog = catalogs.claudeModels(for: connection)
            let selectors = ClaudeComposerModelProjection.selectors(
                model: choice?.model, effort: choice?.effort,
                defaults: catalogs.defaults(for: .claudeCode, connection: connection, workspaceURL: workspaceURL),
                catalog: catalog)
            return .provider(selectors, speed: nil, canChoose: !catalog.isEmpty)
        case .codex:
            return .codex(codexCatalog(choice: choice, catalogs: catalogs, connection: connection))
        case .antigravityCLI:
            let catalog = catalogs.antigravity
            return .provider(antigravitySelectors(choice: choice, catalog: catalog), speed: nil,
                             canChoose: !catalog.isEmpty)
        default:
            return nil
        }
    }

    static func antigravitySelectors(choice: NewTaskModelChoice?, catalog: [HarnessModelOption]) -> [ProviderCapabilitySelector] {
        let defaultChoice = ProviderCapabilityChoice(value: "default", name: L10n.string("Default"), description: nil)
        let current = catalog.first { $0.value == choice?.model }
        var selectors = [ProviderCapabilitySelector(
            id: StructuredHeadlessOptionID.model, name: L10n.string("Model"), description: nil, category: "model",
            currentValue: current?.value ?? "default",
            choices: [defaultChoice] + catalog.map { ProviderCapabilityChoice(value: $0.value, name: $0.name, description: nil) })]
        if let current, !current.effortLevels.isEmpty {
            selectors.append(ProviderCapabilitySelector(
                id: StructuredHeadlessOptionID.reasoningEffort, name: L10n.string("Reasoning effort"), description: nil,
                category: "thought_level",
                currentValue: choice?.effort.flatMap { current.effortLevels.contains($0) ? $0 : nil } ?? "default",
                choices: [defaultChoice] + current.effortLevels.map {
                    ProviderCapabilityChoice(value: $0, name: CodexReasoningLabel.name($0), description: nil)
                }))
        }
        return selectors
    }

    static func choosing(_ picked: ComposerSessionChoice, harness: HarnessKind, choice: NewTaskModelChoice?,
                         catalogs: HarnessModelCatalogStore, connection: ProviderConnection?,
                         workspaceURL: URL?) -> NewTaskModelChoice? {
        switch picked {
        case let .providerOption(id, value):
            choosing(id, value: value, harness: harness, choice: choice, catalogs: catalogs, connection: connection,
                     workspaceURL: workspaceURL)
        case let .codexRunLocation(location):
            harness == .codex ? choosing(location, choice: choice) : nil
        case let .codexModel(selection):
            harness == .codex ? choosing(selection, choice: choice) : nil
        }
    }

    nonisolated static let codexPermissionID = "runLocation"

    static func choosing(_ location: CodexRunLocation, choice: NewTaskModelChoice?) -> NewTaskModelChoice {
        var chosen = choice ?? NewTaskModelChoice(model: nil)
        chosen.permissionMode = location.storedValue
        return chosen
    }

    static func choosing(_ selection: CodexModelSelection, choice: NewTaskModelChoice?) -> NewTaskModelChoice {
        var chosen = NewTaskModelChoice(selection)
        chosen.permissionMode = choice?.permissionMode
        return chosen
    }

    static func choosing(_ id: String, value: String, harness: HarnessKind, choice: NewTaskModelChoice?,
                         catalogs: HarnessModelCatalogStore, connection: ProviderConnection?,
                         workspaceURL: URL?) -> NewTaskModelChoice? {
        switch harness {
        case .claudeCode:
            if id == ClaudeLaunchOption.permissionMode {
                guard ClaudePermissionMode.selectable.contains(value) else { return nil }
                var chosen = choice ?? NewTaskModelChoice(model: nil)
                chosen.permissionMode = value
                return chosen
            }
            let model = choice?.model
                ?? catalogs.defaults(for: .claudeCode, connection: connection, workspaceURL: workspaceURL)?.model
                ?? ClaudeComposerModelProjection.defaultModel
            return ClaudeComposerModelProjection.choosing(id, value: value, model: model, effort: choice?.effort,
                                                          catalog: catalogs.claudeModels(for: connection))
                .map { NewTaskModelChoice(model: id == "model" ? $0.model : choice?.model, effort: $0.effort,
                                          permissionMode: choice?.permissionMode) }
        case .codex:
            if id == codexPermissionID {
                return CodexRunLocation(rawValue: value).map { choosing($0, choice: choice) }
            }
            let catalog = codexCatalog(choice: choice, catalogs: catalogs, connection: connection)
            return CodexModelMenuProjection.selection(id: id, value: value, catalog: catalog)
                .map { choosing($0, choice: choice) }
        case .antigravityCLI:
            var chosen = choice ?? NewTaskModelChoice(model: nil)
            switch id {
            case StructuredHeadlessOptionID.permissionMode:
                guard AntigravityPermissionMode.askingSelector(current: chosen.permissionMode, offered: catalogs.antigravityModes)
                    .choices.contains(where: { $0.value == value })
                else { return nil }
                chosen.permissionMode = value == AntigravityPermissionMode.standard ? nil : value
            case StructuredHeadlessOptionID.model:
                if value == "default" {
                    chosen.model = nil
                    chosen.effort = nil
                } else {
                    guard let model = catalogs.antigravity.first(where: { $0.value == value }) else { return nil }
                    chosen.model = value
                    if let effort = chosen.effort, !model.effortLevels.contains(effort) { chosen.effort = nil }
                }
            case StructuredHeadlessOptionID.reasoningEffort:
                if value == "default" {
                    chosen.effort = nil
                } else {
                    guard let model = catalogs.antigravity.first(where: { $0.value == chosen.model }),
                          model.effortLevels.contains(value) else { return nil }
                    chosen.effort = value
                }
            default:
                return nil
            }
            return chosen
        default:
            return nil
        }
    }

    private static func codexCatalog(choice: NewTaskModelChoice?, catalogs: HarnessModelCatalogStore,
                                     connection: ProviderConnection?) -> CodexModelCatalog {
        CodexComposerModelProjection.catalog(
            live: CodexModelCatalog(), stored: choice?.codexSelection,
            defaults: catalogs.defaults(for: .codex, connection: connection, workspaceURL: nil),
            cached: catalogs.codexModels(for: connection))
    }
}
