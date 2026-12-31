import Foundation
import Observation

struct BotAgentChoice: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
}

struct BotSummary: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var face: BotFaceSource
    var device: String
    var agent: String?
    var isOnline: Bool
}

enum BotScreen: Equatable, Sendable {
    case start
    case review
    case chat(String)
}

enum BotHomeRecipient: Equatable, Sendable {
    case newTask
    case bot(String)
    case personalAgent(String)

    static let defaultsKey = "YardletHomeRecipient"

    var stored: String {
        switch self {
        case .newTask: "task"
        case let .bot(id): "bot:" + id
        case let .personalAgent(id): "agent:" + id
        }
    }

    init(stored: String?) {
        guard let stored else { self = .newTask; return }
        if stored.hasPrefix("bot:") { self = .bot(String(stored.dropFirst(4))) }
        else if stored.hasPrefix("agent:") { self = .personalAgent(String(stored.dropFirst(6))) }
        else { self = .newTask }
    }
}

@MainActor @Observable
final class BotCenter {
    struct Services {
        var state: BotStateStore
        var definitions: BotDefinitionStore
        var archive: any ConversationArchiveStore
        var runner: any BotRunner
        var workingRoot: URL
        var outboxURL: URL?
        var device: String
        var workspaceID = "default"
        var filler: (any BotSketchFilling)?
        var imaging: (any BotFaceImaging)?
        var drawer: BotFaceDrawer?
        var drawingAgents: @MainActor () -> [BotFaceDrawingAgent] = { [] }
        var agents: @MainActor () -> [BotAgentChoice]
        var mailAccounts: @MainActor () -> [String] = { [] }
        var deviceOnline: @MainActor (String) -> Bool
        var draftSender: @MainActor (String) -> (any BotDraftSending)? = { _ in nil }
        var channelAllowed: @MainActor (String) -> @Sendable (BotDraftContent) async -> Bool = { _ in { _ in false } }
        var instructionFiles: @MainActor (String) -> [BotInstructionFile] = { _ in [] }
        var openFile: @MainActor (URL) -> Void = { _ in }
        var now: @Sendable () -> Date = Date.init
    }

    @ObservationIgnored let services: Services
    @ObservationIgnored let defaults: UserDefaults?
    private(set) var bots: [BotSummary] = []
    var screen: BotScreen? {
        didSet { screenWindow = screen == nil ? nil : activeWindow }
    }
    var aboutBotID: String? {
        didSet { aboutWindow = aboutBotID == nil ? nil : activeWindow }
    }
    private(set) var screenWindow: UUID?
    private(set) var aboutWindow: UUID?
    @ObservationIgnored var activeWindow: UUID?
    @ObservationIgnored var isShowing: @MainActor (_ botID: String) -> Bool = { _ in false }
    @ObservationIgnored var onForget: @MainActor (_ botID: String) -> Void = { _ in }
    var sketch: BotSketch?
    private(set) var isFilling = false
    private(set) var fillProblem: String?
    private(set) var createProblem: String?
    var recipient: BotHomeRecipient {
        didSet { defaults?.set(recipient.stored, forKey: BotHomeRecipient.defaultsKey) }
    }

    private(set) var rows: [String: [BotChatRow]] = [:]
    private(set) var working: Set<String> = []
    private(set) var drafts: [String: [BotDraftCard]] = [:]
    private(set) var rules: [String: BotRuleProposal] = [:]
    private(set) var replies: [String: Int] = [:]
    private(set) var focus: BotSourceRef?
    var calls: [String: [BotCall]] = [:]
    var heldCalls: [String: Int] = [:]
    @ObservationIgnored var callRuns: [String: Task<Void, Never>] = [:]
    @ObservationIgnored let otherAIs: BotOtherAISessions
    @ObservationIgnored weak var tasks: (any BotCallTasks)?
    @ObservationIgnored var agentWindows: [BotAgentWindow] = []
    @ObservationIgnored weak var firstAgents: (any BotCallPersonalAgents)?
    @ObservationIgnored var outbox: BotOutbox
    @ObservationIgnored var failures: [String: (date: Date, message: String)] = [:]
    @ObservationIgnored var runtimes: [String: BotRuntime] = [:]
    @ObservationIgnored var gates: [String: BotDraftGate] = [:]
    @ObservationIgnored private var fillTask: Task<Void, Never>?
    @ObservationIgnored var previewFolder: URL?
    @ObservationIgnored var sending: [String: [BotChatRow]] = [:]
    @ObservationIgnored var outboxInFlight: Set<String> = []
    @ObservationIgnored var showHarnesses: @MainActor () -> Void = {}

    init(services: Services, defaults: UserDefaults? = .yardlet) {
        self.services = services
        self.defaults = defaults
        outbox = BotOutbox(url: services.outboxURL)
        otherAIs = BotOtherAISessions(runner: services.runner, scratch: services.workingRoot.deletingLastPathComponent()
            .appending(path: "bot-scratch/calls", directoryHint: .isDirectory))
        recipient = BotHomeRecipient(stored: defaults?.string(forKey: BotHomeRecipient.defaultsKey))
        reloadBots()
        if case let .bot(id) = recipient, !bots.contains(where: { $0.id == id }) { recipient = .newTask }
    }

    var agents: [BotAgentChoice] { services.agents() }

    func bot(_ id: String) -> BotSummary? { bots.first { $0.id == id } }

    func reloadBots() {
        let ids = (try? services.state.botIDs()) ?? []
        bots = ids.compactMap { id in
            guard let active = try? services.definitions.active(botID: id) else { return nil }
            let definition = active.definition
            let device = definition.device ?? services.device
            return BotSummary(id: id, name: definition.name,
                              face: BotFaceSource.of(definition.look, in: try? services.definitions.folder(for: id)),
                              device: device, agent: definition.agent, isOnline: services.deviceOnline(device))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        deliverWaiting()
    }

    func open(_ screen: BotScreen?) {
        self.screen = screen
        if case let .chat(id) = screen { prepareChat(id) }
    }

    func prepareChat(_ id: String) {
        replies[id] = nil
        Task { await reload(id) }
    }

    func close() {
        screen = nil
        aboutBotID = nil
    }

    func close(in window: UUID?) {
        guard let window else { return close() }
        if screenWindow == nil || screenWindow == window { screen = nil }
        if aboutWindow == nil || aboutWindow == window { aboutBotID = nil }
    }

    func showsScreen(in window: UUID?) -> Bool {
        screen != nil && (window == nil || screenWindow == nil || screenWindow == window)
    }

    func showsAbout(_ botID: String, in window: UUID?) -> Bool {
        aboutBotID == botID && (window == nil || aboutWindow == nil || aboutWindow == window)
    }

    func markRead(_ botID: String) {
        if replies[botID] != nil { replies[botID] = nil }
    }

    func start() {
        fillTask?.cancel()
        dropPreview()
        sketch = nil
        fillProblem = nil
        createProblem = nil
        isFilling = false
        screen = .start
    }

    func useTemplate(_ template: BotTemplate) {
        sketch = template.sketch(agent: defaultAgent(), device: services.device, mailAccounts: services.mailAccounts())
        screen = .review
    }

    func fillInDirectly() {
        sketch = .blank(agent: defaultAgent(), device: services.device)
        screen = .review
    }

    func fill(from sentence: String) {
        let sentence = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty, let filler = services.filler, let agent = defaultAgent() else { return }
        var blank = BotSketch.blank(agent: agent, device: services.device)
        blank.origin = .sentence
        let offered = offeredAccess
        isFilling = true
        fillProblem = nil
        let window = screenWindow ?? activeWindow
        fillTask = Task { [weak self] in
            do {
                let filled = try await filler.fill(sentence, agent: agent, into: blank, offered: offered)
                guard !Task.isCancelled, let self else { return }
                self.isFilling = false
                self.sketch = filled
                self.screen = .review
                self.screenWindow = window
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isFilling = false
                self.fillProblem = L10n.string("Couldn't fill this in. Try again, or fill it in directly.")
            }
        }
    }

    var offeredAccess: [BotAccessItem] { BotAccessItem.offered(mailAccounts: services.mailAccounts()) }

    func defaultAgent() -> String? {
        let choices = agents
        return choices.first { reasons(for: $0.id, access: [:]).isEmpty }?.id ?? choices.first?.id
    }

    func agentName(_ harnessID: String) -> String {
        agents.first { $0.id == harnessID }?.name ?? harnessID
    }

    func failureText(_ message: String, botID: String) -> String {
        guard let agent = bot(botID)?.agent else { return message }
        switch message {
        case "\(BotRuntimeError.agentCannotReadMailOrCalendar(agent))": return BotText.cannotReadMailOrCalendar(agentName(agent))
        case "\(BotRuntimeError.unknownAgent(agent))":
            return L10n.format("%@ isn't available on this device. Choose another AI under Replies from.", agentName(agent))
        default: return message
        }
    }

    func reasons(for harnessID: String, access: [String: BotAccessGrant]) -> [BotAgentFitReason] {
        guard let profile = services.runner.profile(for: harnessID) else { return BotAgentFitReason.allCases }
        return BotAgentFit.reasons(BotDefinition(name: "", access: access), on: profile)
    }

    @discardableResult
    func create() -> String? {
        guard let sketch, sketch.canCreate else { return nil }
        createProblem = nil
        do {
            let botID = UUID().uuidString
            var definition = sketch.definition
            let active = try services.definitions.create(.new(definition), instructions: sketch.instructions,
                                                         workspaceID: services.workspaceID, botID: botID)
            if case let .image(data, crop)? = sketch.picture, let imaging = services.imaging {
                let folder = try services.definitions.folder(for: botID)
                definition.look = try BotFaceMedia.store(data, crop: crop, in: folder, root: services.definitions.root,
                                                         imaging: imaging)
                var document = active.document
                document.update { $0.look = definition.look }
                _ = try services.definitions.save(document, instructions: sketch.instructions, botID: botID)
            }
            let folder = try BotWorkingFolders.allocate(named: definition.name, in: services.workingRoot)
            try services.state.setWorkingFolder(folder, botID: botID)
            self.sketch = nil
            dropPreview()
            reloadBots()
            open(.chat(botID))
            return botID
        } catch {
            createProblem = L10n.string("Couldn't create this bot.")
            return nil
        }
    }

    func noteReply(_ botID: String) {
        guard screen != .chat(botID), !isShowing(botID) else { return }
        replies[botID, default: 0] += 1
    }

    func jump(to source: BotSourceRef) {
        guard let botID = bots.first(where: { $0.id == source.taskID })?.id ?? bots.first(where: {
            UUID(uuidString: $0.id)?.uuidString == source.taskID
        })?.id else { return }
        aboutBotID = nil
        focus = source
        open(.chat(botID))
    }

    func clearFocus() { focus = nil }

    func setDrafts(_ cards: [BotDraftCard], for botID: String) { drafts[botID] = cards }
    func setRule(_ proposal: BotRuleProposal?, for botID: String) { rules[botID] = proposal }
    func setRows(_ rows: [BotChatRow], for botID: String) { self.rows[botID] = rows }
    func setWorking(_ isWorking: Bool, _ botID: String) {
        if isWorking { working.insert(botID) } else { working.remove(botID) }
    }

    func forget(_ botID: String) {
        rows[botID] = nil
        sending[botID] = nil
        drafts[botID] = nil
        rules[botID] = nil
        replies[botID] = nil
        closeCalls(in: .bot(botID, name: ""), deletes: false)
        calls[BotParty.bot(botID, name: "").key] = nil
        heldCalls[BotParty.bot(botID, name: "").key] = nil
        outbox.remove(botID: botID)
        if recipient == .bot(botID) { recipient = .newTask }
        if screen == .chat(botID) { screen = nil }
        if aboutBotID == botID { aboutBotID = nil }
        onForget(botID)
    }
}
