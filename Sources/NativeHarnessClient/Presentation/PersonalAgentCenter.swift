import Foundation
import Observation

@MainActor @Observable
final class PersonalAgentConversation {
    let draft: PersonalAgentDraft
    let optionReply: PersonalAgentOptionReply
    var requests: [String: PersonalAgentInputRequest] = [:]
    var messages: [PersonalAgentMessage] = []
    var sentMessages: [PersonalAgentMessage] = []
    var visibleMessages: [PersonalAgentMessage] {
        let known = Set(messages.map(\.id))
        return messages + sentMessages.filter { !known.contains($0.id) }
    }
    var before: String?
    var anchor: String?
    var loaded = false
    var isLoading = false
    var roomLifecycle: String?
    var allowsAttachments: Bool { DotsProjection.allowsAttachments(lifecycle: roomLifecycle) }
    var allowsReplies: Bool { DotsProjection.allowsAttachments(lifecycle: roomLifecycle) }
    let replies = PersonalAgentReplies()
    @ObservationIgnored var hasCompleteTail = false
    @ObservationIgnored var loadID: UUID?
    @ObservationIgnored var lastReadAt: Date?
    @ObservationIgnored var lastReadAttemptAt: Date?
    var failure: PersonalAgentFailure?
    var olderFailure: PersonalAgentFailure?

    init(draft: PersonalAgentDraft = PersonalAgentDraft(), optionReply: PersonalAgentOptionReply = PersonalAgentOptionReply()) {
        self.draft = draft
        self.optionReply = optionReply
    }

    func forgetSecureInput() {
        for item in requests.values where item.isSecureForm { item.clearInput() }
    }

    func close() {
        requests.values.forEach { $0.close() }
    }
}

@MainActor @Observable
final class PersonalAgentDetails {
    enum Part<Value: Equatable>: Equatable {
        case loading, loaded(Value), failed(PersonalAgentFailure)
        var value: Value? { if case let .loaded(value) = self { value } else { nil } }
    }
    var activity: Part<[PersonalAgentActivity]> = .loading
    var activityCursor: String?
    var isLoadingMoreActivity = false
    @ObservationIgnored var refreshEpoch = 0
    var schedules: Part<[PersonalAgentSchedule]> = .loading
    var computers: Part<[PersonalAgentComputer]> = .loading
    var memory: Part<[PersonalAgentMemoryFile]> = .loading
    var savingMemory: Set<PersonalAgentMemoryFile.Kind> = []
    var memoryFailures: [PersonalAgentMemoryFile.Kind: PersonalAgentFailure] = [:]
    var outputs: PersonalAgentOutputs?
    var threads: PersonalAgentThreadList?
}

@MainActor @Observable
final class PersonalAgentThreadList {
    var state: PersonalAgentDetails.Part<[PersonalAgentThread]> = .loading
    @ObservationIgnored var started = false
    var tasks: [PersonalAgentThread] { state.value?.filter { $0.kind == .task } ?? [] }
}

struct PersonalAgentFileTarget {
    let agent: PersonalAgent
    let draft: PersonalAgentDraft
    let generation: Int
}

@MainActor @Observable
final class PersonalAgentActivityReading {
    let agentID: PersonalAgentIdentity
    let activity: PersonalAgentActivity
    let isBoundThread: Bool
    var history: PersonalAgentActivityHistory
    @ObservationIgnored fileprivate var tasks: [Task<Void, Never>] = []

    init(agentID: PersonalAgentIdentity, activity: PersonalAgentActivity, isBoundThread: Bool = false) {
        self.agentID = agentID
        self.activity = activity
        self.isBoundThread = isBoundThread
        history = PersonalAgentActivityHistory(threadID: activity.id)
    }

    func thread(from reader: any PersonalAgentClient, for agent: PersonalAgent) async throws -> CodexThreadState {
        isBoundThread ? try await reader.outputThread(activity.id, for: agent)
            : try await reader.activityThread(activity.id, for: agent)
    }

    func turns(after cursor: String?, from reader: any PersonalAgentClient, for agent: PersonalAgent) async throws -> CodexTurnPage {
        isBoundThread ? try await reader.outputTurns(activity.id, cursor: cursor, for: agent)
            : try await reader.activityTurns(activity.id, cursor: cursor, for: agent)
    }

    func items(of turnID: String, after cursor: String?, from reader: any PersonalAgentClient,
               for agent: PersonalAgent) async throws -> CodexItemPage {
        isBoundThread ? try await reader.outputItems(activity.id, turnID: turnID, cursor: cursor, for: agent)
            : try await reader.activityItems(activity.id, turnID: turnID, cursor: cursor, for: agent)
    }

    fileprivate func cancel() {
        tasks.forEach { $0.cancel() }
        tasks = []
    }
}

@MainActor
protocol PersonalAgentThumbnailStore: AnyObject {
    func forgetFailures()
}

@MainActor @Observable
final class PersonalAgentCenter {
    private(set) var agents: [PersonalAgent] = []
    private(set) var selectedID: PersonalAgentIdentity?
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var failure: PersonalAgentFailure?
    private(set) var isReconnecting = false
    private(set) var sourceKey: String?
    @ObservationIgnored private var draftSourceKey = ""
    @ObservationIgnored private(set) var client: PersonalAgentRouter?
    @ObservationIgnored private(set) var providerIDs: [PersonalAgentProviderID] = []
    private(set) var providerFailures: [PersonalAgentProviderID: PersonalAgentFailure] = [:]
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private var events: Task<Void, Never>?
    @ObservationIgnored private var pendingRefresh = false
    @ObservationIgnored private let drafts: PersonalAgentDrafts
    @ObservationIgnored private let preparer: any PersonalAgentFilePreparing
    @ObservationIgnored private var uploads: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var uploadQueues: [ObjectIdentifier: Task<Void, Never>] = [:]
    @ObservationIgnored let responses: any DotsResponseJournal
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }
    @ObservationIgnored var revealRefreshCooldown: TimeInterval = 5
    @ObservationIgnored var onReconnect: (@MainActor () -> Void)?
    @ObservationIgnored private var revealRefresh: Task<Void, Never>?
    @ObservationIgnored private var lastConnectAttemptAt: Date?
    private var conversations: [PersonalAgentIdentity: PersonalAgentConversation] = [:]
    private var detailsByAgent: [PersonalAgentIdentity: PersonalAgentDetails] = [:]
    private(set) var activityReading: PersonalAgentActivityReading?
    private var avatarData: [AvatarKey: Data] = [:]
    @ObservationIgnored private var unavailableAvatars: Set<AvatarKey> = []
    @ObservationIgnored private var avatarTask: Task<Void, Never>?
    private var spriteSheets: [String: PersonalAgentSpriteSheet] = [:]
    @ObservationIgnored private var unavailableSprites: Set<String> = []
    @ObservationIgnored var thumbnailStore: (any PersonalAgentThumbnailStore)?
    private(set) var liveStatus: PersonalAgentStatus = .idle
    private(set) var liveMotion: PersonalAgentSpriteLayout.Motion = .idle
    @ObservationIgnored private var live: Task<Void, Never>?
    @ObservationIgnored private var liveKey: (identity: PersonalAgentIdentity, generation: Int)?
    private var resumedSinceRead: Set<PersonalAgentIdentity> = []
    @ObservationIgnored private var visibleReporters: Set<UUID> = []
    private var isVisible: Bool { !visibleReporters.isEmpty }
    static let windowReporter = UUID()
    @ObservationIgnored weak var watch: PersonalAgentWatch? {
        didSet { if oldValue !== watch { oldValue?.setShown(nil, by: ObjectIdentifier(self)); reportShown() } }
    }
    @ObservationIgnored private var preferredID: PersonalAgentIdentity?
    @ObservationIgnored let readings: PersonalAgentReadings?
    @ObservationIgnored private var keptAccounts: [PersonalAgentProviderID: (accountID: String, userID: String)] = [:]

    private struct AvatarKey: Hashable {
        let identity: PersonalAgentIdentity
        let version: String
    }

    var selected: PersonalAgent? { agents.first { $0.id == selectedID } }
    var conversation: PersonalAgentConversation? { selectedID.flatMap { conversations[$0] } }
    var details: PersonalAgentDetails? { selectedID.flatMap { detailsByAgent[$0] } }

    func avatar(for agent: PersonalAgent) -> Data? {
        agent.avatar.flatMap { avatarData[AvatarKey(identity: agent.id, version: $0.version)] }
    }

    func spriteSheet(for agent: PersonalAgent) -> PersonalAgentSpriteSheet? {
        agent.petID.flatMap { spriteSheets[agent.provider.scoped($0)] }
    }

    func motion(for agent: PersonalAgent) -> PersonalAgentSpriteLayout.Motion {
        agent.id == selectedID ? liveMotion : .idle
    }

    func status(for agent: PersonalAgent) -> PersonalAgentStatus {
        agent.id == selectedID ? liveStatus : PersonalAgentStatus(live: nil, isPaused: isPaused(agent))
    }

    func isPaused(_ agent: PersonalAgent) -> Bool { agent.isPaused && !resumedSinceRead.contains(agent.id) }

    init(drafts: PersonalAgentDrafts = PersonalAgentDrafts(),
         preparer: any PersonalAgentFilePreparing = PersonalAgentUnchangedFiles(),
         responses: any DotsResponseJournal = DotsMemoryResponseJournal(),
         readings: PersonalAgentReadings? = nil) {
        self.drafts = drafts
        self.preparer = preparer
        self.responses = responses
        self.readings = readings
    }

    func setVisible(_ visible: Bool, reporter: UUID = PersonalAgentCenter.windowReporter) {
        let was = isVisible
        if visible { visibleReporters.insert(reporter) } else { visibleReporters.remove(reporter) }
        guard isVisible != was else { return }
        if !isVisible { conversation?.forgetSecureInput() } else { lapseInputRequests() }
        reportShown()
        if isVisible {
            observeSelected()
            refreshOnReveal()
        } else {
            stopObserving()
        }
    }

    private func reportShown() {
        watch?.setShown(isVisible ? selectedID : nil, by: ObjectIdentifier(self))
    }

    func windowCameForward() {
        watch?.windowCameForward(of: ObjectIdentifier(self))
        guard isVisible else { return }
        lapseInputRequests()
        refreshOnReveal()
    }

    func refreshOnReveal() {
        guard isVisible, hasLoaded, !isLoading, activityReading == nil, let agent = selected else { return }
        let currentTime = now()
        if let providerFailure = providerFailures[agent.provider] ?? failure {
            guard Self.isRetryableOnReveal(providerFailure),
                  failure.map(Self.endsTheLogin) != true,
                  !providerFailures.values.contains(where: Self.endsTheLogin),
                  let onReconnect else { return }
            if let last = lastConnectAttemptAt, currentTime.timeIntervalSince(last) < revealRefreshCooldown { return }
            lastConnectAttemptAt = currentTime
            onReconnect()
            return
        }
        guard client != nil, let state = conversations[agent.id], !state.isLoading else { return }
        if let stateFailure = state.failure, !Self.isRetryableOnReveal(stateFailure) { return }
        let recent = [state.lastReadAt, state.lastReadAttemptAt].compactMap { $0 }.max()
        if let recent, currentTime.timeIntervalSince(recent) < revealRefreshCooldown { return }
        state.lastReadAttemptAt = currentTime
        let current = generation
        revealRefresh?.cancel()
        revealRefresh = Task { [weak self] in
            guard let self else { return }
            let refreshed = await self.refreshConversation(rereads: true)
            guard refreshed, !Task.isCancelled, self.generation == current, self.selectedID == agent.id else { return }
            if self.conversation?.replies.focus != nil { await self.refreshFocusedReplies() }
        }
    }

    private static func isRetryableOnReveal(_ failure: PersonalAgentFailure) -> Bool {
        switch failure {
        case .network, .unavailable, .gatewayUnavailable: true
        default: false
        }
    }

    func reveal(_ id: PersonalAgentIdentity) async {
        if agents.contains(where: { $0.id == id }) {
            preferredID = nil
            await select(id)
        } else {
            preferredID = id
        }
    }

    private func observeSelected() {
        if let key = liveKey, live != nil, key.identity == selectedID, key.generation == generation, isVisible { return }
        stopObserving()
        guard isVisible, !isLoading, let agent = selected, let client else { return }
        let current = generation
        liveKey = (agent.id, current)
        live = Task { [weak self] in
            let stream = await client.liveState(for: agent)
            for await update in stream {
                guard let self, !Task.isCancelled, self.generation == current, self.selectedID == agent.id else { break }
                switch update {
                case let .state(state): self.showLive(state)
                case let .failed(failure): self.accept(failure, provider: agent.provider)
                }
            }
        }
    }

    private func stopObserving() {
        live?.cancel()
        live = nil
        liveKey = nil
        showLive(nil)
    }

    private func showLive(_ state: PersonalAgentLiveState?) {
        if let agent = selected, agent.isPaused, let thread = state?.threads.first, thread.streamState == .attached,
           thread.isActive == true || thread.isInProgressTurn, !resumedSinceRead.contains(agent.id) {
            resumedSinceRead.insert(agent.id)
        }
        let status = PersonalAgentStatus(live: state, isPaused: selected.map(isPaused) ?? false)
        if status != liveStatus { liveStatus = status }
        if status.motion != liveMotion { liveMotion = status.motion }
    }

    func connect(sourceKey: String, draftSourceKey: String? = nil, makeClient: () -> any PersonalAgentClient) async {
        await connect(sourceKey: sourceKey, draftSourceKey: draftSourceKey, providerIDs: [.dots]) {
            PersonalAgentRouter([(.dots, makeClient())])
        }
    }

    func connect(sourceKey: String, draftSourceKey: String? = nil, providers: [PersonalAgentProvider]) async {
        await connect(sourceKey: sourceKey, draftSourceKey: draftSourceKey, providerIDs: providers.map(\.id)) {
            providers.makeRouter()
        }
    }

    private func readingSource(_ provider: PersonalAgentProviderID) -> String { provider.scoped(draftSourceKey) }

    private func connect(sourceKey: String, draftSourceKey: String?, providerIDs ids: [PersonalAgentProviderID],
                         makeRouter: () -> PersonalAgentRouter) async {
        let sameSource = self.sourceKey == sourceKey
        let oldIdentities = sameSource
            ? Dictionary(agents.map { ($0.id.provider, $0.id) }, uniquingKeysWith: { first, _ in first }) : [:]
        let old = detach()
        let current = generation
        if !sameSource { clear() }
        lastConnectAttemptAt = now()
        self.sourceKey = sourceKey
        self.draftSourceKey = draftSourceKey ?? sourceKey
        providerIDs = ids
        await old?.stop()
        guard current == generation, !Task.isCancelled else { return }
        if agents.isEmpty, !hasLoaded, let readings {
            var kept: [(PersonalAgentProviderID, PersonalAgentReading)] = []
            for id in ids {
                if let reading = await readings.reading(for: readingSource(id)) { kept.append((id, reading)) }
            }
            guard current == generation, !Task.isCancelled else { return }
            if !kept.isEmpty { showKept(kept) }
        }
        let reader = makeRouter()
        client = reader
        isLoading = true
        failure = nil
        do {
            var values = try await reader.agents()
            var failures = await reader.providerFailures()
            guard current == generation, !Task.isCancelled else { return }
            for id in ids where failures[id] == nil {
                guard let old = oldIdentities[id], let next = values.first(where: { $0.id.provider == id })?.id,
                      old.accountID != next.accountID || old.userID != next.userID else { continue }
                if ids.count == 1 { throw PersonalAgentFailure.accountChanged }
                failures[id] = .accountChanged
                values.removeAll { $0.id.provider == id }
            }
            endLogins(failures, of: ids)
            for (id, kept) in keptAccounts where failures[id] == nil {
                let first = values.first { $0.id.provider == id }?.id
                if first.map({ $0.accountID != kept.accountID || $0.userID != kept.userID }) ?? true { dropKept(id) }
                keptAccounts[id] = nil
            }
            for id in ids where failures[id] == nil {
                readings?.noteAgents(values.filter { $0.id.provider == id }, source: readingSource(id))
            }
            let shown = ids.flatMap { id in
                failures[id] == nil ? values.filter { $0.id.provider == id }
                    : agents.filter { $0.id.provider == id }.map { $0.with(connection: .offline) }
            }
            if providerFailures != failures { providerFailures = failures }
            if agents != shown { agents = shown }
            if ids.allSatisfy({ failures[$0] != nil }) { failure = ids.first.flatMap { failures[$0] } }
            hasLoaded = true
            isLoading = false
            lastConnectAttemptAt = now()
            if let preferredID, shown.contains(where: { $0.id == preferredID }) {
                closeActivity()
                selectedID = preferredID
            } else if !shown.contains(where: { $0.id == selectedID }) {
                selectedID = shown.first(where: \.isPrimary)?.id ?? shown.first?.id
            }
            preferredID = nil
            reportShown()
            resumedSinceRead = []
            unavailableAvatars = []
            unavailableSprites = []
            loadAvatars(values, from: reader, generation: current)
            await showSelected()
        } catch {
            let failures = ids.count > 1 ? await reader.providerFailures() : [:]
            guard current == generation, !Task.isCancelled else { return }
            isLoading = false
            lastConnectAttemptAt = now()
            guard ids.count > 1 else { return acceptAll(error) }
            if providerFailures != failures { providerFailures = failures }
            endLogins(failures, of: ids)
            let marked = agents.map { failures[$0.provider] == nil ? $0 : $0.with(connection: .offline) }
            if marked != agents { agents = marked }
            failure = ids.first.flatMap { failures[$0] } ?? error as? PersonalAgentFailure ?? .network
        }
    }

    private func endLogins(_ failures: [PersonalAgentProviderID: PersonalAgentFailure], of ids: [PersonalAgentProviderID]) {
        for id in ids {
            guard let failure = failures[id], Self.endsTheLogin(failure) else { continue }
            if !draftSourceKey.isEmpty { readings?.forget(source: readingSource(id)) }
            remove(id)
        }
    }

    private func showKept(_ readings: [(PersonalAgentProviderID, PersonalAgentReading)]) {
        var shown: [PersonalAgent] = []
        for (id, kept) in readings {
            let listed = kept.agents.filter { $0.id.provider == id }
            keptAccounts[id] = (kept.accountID, kept.userID)
            shown += listed
            for agent in listed {
                guard let avatar = agent.avatar, let data = kept.avatars[
                    PersonalAgentReading.pictureKey(agentID: agent.id.agentID, version: avatar.version)] else { continue }
                avatarData[AvatarKey(identity: agent.id, version: avatar.version)] = data
            }
            spriteSheets.merge(kept.sheets.map { (id.scoped($0.key), $0.value) }) { first, _ in first }
        }
        agents = shown
        hasLoaded = true
        if let preferredID, shown.contains(where: { $0.id == preferredID }) {
            selectedID = preferredID
        } else {
            selectedID = shown.first(where: \.isPrimary)?.id ?? shown.first?.id
        }
        if let selectedID { prepareConversation(selectedID) }
        reportShown()
    }

    private func dropKept(_ provider: PersonalAgentProviderID) {
        if selectedID.map({ $0.provider == provider }) ?? true { selectedID = nil }
        reportShown()
        let pets = Set(agents.filter { $0.id.provider == provider }.compactMap(\.petID).map(provider.scoped))
        conversations.filter { $0.key.provider == provider }.values.forEach { $0.close() }
        conversations = conversations.filter { $0.key.provider != provider }
        detailsByAgent = detailsByAgent.filter { $0.key.provider != provider }
        avatarData = avatarData.filter { $0.key.identity.provider != provider }
        spriteSheets = spriteSheets.filter { !pets.contains($0.key) }
    }

    private func remove(_ provider: PersonalAgentProviderID) {
        if selectedID?.provider == provider {
            stopObserving()
            closeActivity()
            cancelOutputs()
            events?.cancel()
            revealRefresh?.cancel()
            revealRefresh = nil
        }
        dropKept(provider)
        keptAccounts[provider] = nil
        agents.removeAll { $0.id.provider == provider }
    }

    private func prepareConversation(_ id: PersonalAgentIdentity) {
        guard conversations[id] == nil else { return }
        let state = PersonalAgentConversation(draft: drafts.draft(source: draftSourceKey, identity: id),
            optionReply: drafts.optionReply(source: draftSourceKey, identity: id))
        conversations[id] = state
        guard let room = readings?.room(of: id, source: readingSource(id.provider)) else { return }
        state.messages = room.messages
        state.roomLifecycle = room.lifecycle
        reconcileReplies(state)
    }

    func select(_ id: PersonalAgentIdentity) async {
        guard agents.contains(where: { $0.id == id }), selectedID != id else { return }
        conversation?.forgetSecureInput()
        closeActivity()
        cancelOutputs()
        events?.cancel()
        revealRefresh?.cancel()
        revealRefresh = nil
        selectedID = id
        reportShown()
        stopObserving()
        if isLoading { return prepareConversation(id) }
        await showSelected()
    }

    private func showSelected() async {
        guard let agent = selected, let client else { return }
        let current = generation
        prepareConversation(agent.id)
        refreshDetails()
        await refreshConversation()
        guard selectedID == agent.id, current == generation, !Task.isCancelled else { return }
        events?.cancel()
        events = Task { [weak self] in
            let stream = await client.updates(for: agent)
            for await update in stream {
                guard let self, !Task.isCancelled, self.generation == current, self.selectedID == agent.id else { break }
                switch update {
                case .connected: self.isReconnecting = false
                case .reconnecting: self.isReconnecting = true
                case let .failed(failure): self.accept(failure, provider: agent.provider)
                case .changed:
                    Task { await self.refreshFocusedReplies() }
                    if self.conversation?.isLoading == true { self.pendingRefresh = true }
                    else { await self.refreshConversation() }
                }
            }
        }
        observeSelected()
    }

    @discardableResult
    func refreshConversation(older: Bool = false, rereads: Bool = false) async -> Bool {
        guard let agent = selected, let reader = client, let state = conversations[agent.id], !state.isLoading else { return false }
        let before = older ? state.before : nil
        if older && before == nil { return false }
        let current = generation
        let loadID = UUID()
        let acceptedBeforeRead = Set(state.sentMessages.map(\.id))
        state.loadID = loadID
        state.isLoading = true
        defer {
            if state.loadID == loadID { state.isLoading = false; state.loadID = nil }
        }
        if older { state.olderFailure = nil } else { state.failure = nil }
        var succeeded = false
        let epoch = state.replies.beginRead()
        do {
            if rereads { try await reader.rereadMessages(for: agent) }
            let page = try await reader.messages(for: agent, before: before)
            guard current == generation, !Task.isCancelled else { return false }
            let previousIDs = Set(state.messages.map(\.id))
            var incoming = page.messages
            var cursor = page.before
            if !older, state.loaded, !previousIDs.isEmpty {
                var visited = Set<String>()
                let oldest = state.messages.first!
                func reachesBoundary() -> Bool {
                    if incoming.contains(where: { $0.id == oldest.id }) { return true }
                    if let target = oldest.createdAt, let start = incoming.first?.createdAt { return start <= target }
                    return false
                }
                while !incoming.isEmpty, !reachesBoundary(), let next = cursor {
                    guard visited.insert(next).inserted else { throw PersonalAgentFailure.invalidResponse }
                    let preceding = try await reader.messages(for: agent, before: next)
                    guard current == generation, !Task.isCancelled else { return false }
                    incoming = DotsProjection.merge(preceding.messages, with: incoming, older: false)
                    cursor = preceding.before
                    if preceding.messages.isEmpty { break }
                }
            }
            let shown = older ? DotsProjection.merge(state.messages, with: incoming, older: true) : incoming
            if state.messages != shown { state.messages = shown }
            state.replies.noteRoom(incoming, epoch: epoch)
            let outputs = detailsByAgent[agent.id]?.outputs
            outputs?.noteRoom(incoming)
            if !older, let lifecycle = page.roomLifecycle, state.roomLifecycle != lifecycle { state.roomLifecycle = lifecycle }
            let confirmed = Set(state.messages.map(\.id))
            state.sentMessages.removeAll { confirmed.contains($0.id) || (!older && acceptedBeforeRead.contains($0.id)) }
            if let request = state.draft.pending,
               state.messages.contains(where: { $0.author == .person && $0.requestID == request.requestID }) {
                state.draft.accepted(request.requestID)
            }
            let earlier = older && page.messages.allSatisfy({ previousIDs.contains($0.id) }) ? nil : cursor
            if state.before != earlier { state.before = earlier }
            if !state.loaded { state.loaded = true }
            outputs?.noteConversation(before: state.before, loaded: true)
            if !older {
                state.hasCompleteTail = true
                let readAt = now()
                state.lastReadAt = readAt
                state.lastReadAttemptAt = readAt
                readings?.noteRoom(state.messages, lifecycle: state.roomLifecycle, of: agent, source: readingSource(agent.provider))
            }
            succeeded = true
            reconcileReplies(state)
            syncInputRequests(state, agent: agent)
        } catch {
            guard current == generation, !Task.isCancelled else { return false }
            let failure = error as? PersonalAgentFailure ?? .network
            if older { state.olderFailure = failure } else { state.failure = failure; state.lastReadAttemptAt = now() }
            if !older, state.hasCompleteTail { state.hasCompleteTail = false; reconcileReplies(state) }
            if failure == .accountChanged || failure == .signInRequired { accept(failure, provider: agent.provider) }
        }
        state.isLoading = false
        if pendingRefresh, current == generation {
            pendingRefresh = false
            await refreshConversation()
        }
        return succeeded
    }

    func refreshDetails() {
        guard let agent = selected, let reader = client else { return }
        let current = generation
        let details = detailsByAgent[agent.id] ?? PersonalAgentDetails()
        detailsByAgent[agent.id] = details
        details.refreshEpoch += 1
        details.outputs?.cancel()
        let outputs = PersonalAgentOutputs(roomID: agent.id.roomID)
        if let state = conversations[agent.id], state.loaded {
            outputs.noteRoom(state.messages)
            outputs.noteConversation(before: state.before, loaded: true)
        }
        details.outputs = outputs
        let threads = PersonalAgentThreadList()
        if let known = details.threads?.state.value { threads.state = .loaded(known) }
        details.threads = threads
        let epoch = details.refreshEpoch
        details.activityCursor = nil
        Task {
            do {
                let page = try await reader.activity(for: agent, cursor: nil)
                guard current == generation, epoch == details.refreshEpoch else { return }
                details.activity = .loaded(page.items)
                details.activityCursor = page.cursor
            } catch {
                if current == generation, epoch == details.refreshEpoch { details.activity = .failed(detailFailure(error, provider: agent.provider)) }
            }
        }
        Task {
            do {
                let values = try await reader.schedules(for: agent)
                if current == generation, epoch == details.refreshEpoch { details.schedules = .loaded(values) }
            } catch {
                if current == generation, epoch == details.refreshEpoch { details.schedules = .failed(detailFailure(error, provider: agent.provider)) }
            }
        }
        if agent.capabilities.contains(.memoryFiles) {
            Task { await loadMemory(agent, from: reader, into: details, generation: current, epoch: epoch) }
        }
        Task {
            do {
                let values = try await reader.computers(for: agent)
                if current == generation, epoch == details.refreshEpoch { details.computers = .loaded(values) }
            } catch {
                if current == generation, epoch == details.refreshEpoch { details.computers = .failed(detailFailure(error, provider: agent.provider)) }
            }
        }
    }

    private func loadMemory(_ agent: PersonalAgent, from reader: PersonalAgentRouter, into details: PersonalAgentDetails,
                            generation current: Int, epoch: Int) async {
        do {
            let files = try await reader.memoryFiles(for: agent)
            if current == generation, epoch == details.refreshEpoch { details.memory = .loaded(files) }
        } catch {
            if current == generation, epoch == details.refreshEpoch { details.memory = .failed(detailFailure(error, provider: agent.provider)) }
        }
    }

    func revertMemory(_ kind: PersonalAgentMemoryFile.Kind) async {
        guard let agent = selected, let reader = client, let details = detailsByAgent[agent.id] else { return }
        let current = generation
        details.memoryFailures[kind] = nil
        do {
            let files = try await reader.memoryFiles(for: agent)
            guard current == generation, let fresh = files.first(where: { $0.kind == kind }) else { return }
            guard let shown = details.memory.value else { details.memory = .loaded(files); return }
            details.memory = .loaded(shown.map { $0.kind == kind ? fresh : $0 })
        } catch {
            if current == generation { details.memoryFailures[kind] = detailFailure(error, provider: agent.provider) }
        }
    }

    @discardableResult
    func saveMemoryFile(_ file: PersonalAgentMemoryFile, text: String) async -> Bool {
        guard let agent = selected, let reader = client, let details = detailsByAgent[agent.id],
              !details.savingMemory.contains(file.kind) else { return false }
        let current = generation
        details.savingMemory.insert(file.kind)
        defer { details.savingMemory.remove(file.kind) }
        do {
            let saved = try await reader.saveMemoryFile(file.kind, text: text, replacing: file.revision, for: agent)
            guard current == generation else { return false }
            details.memoryFailures[file.kind] = nil
            if let files = details.memory.value {
                details.memory = .loaded(files.map { $0.kind == saved.kind ? saved : $0 })
            } else {
                await loadMemory(agent, from: reader, into: details, generation: current, epoch: details.refreshEpoch)
            }
            return true
        } catch {
            if current == generation { details.memoryFailures[file.kind] = detailFailure(error, provider: agent.provider) }
            return false
        }
    }

    func cancelTurn() async {
        guard let agent = selected, agent.capabilities.contains(.stopTurn), let reader = client else { return }
        let draft = conversation?.draft
        draft?.editor.notice = nil
        do {
            try await reader.cancelTurn(for: agent)
        } catch {
            draft?.editor.notice = detailFailure(error, provider: agent.provider).message
        }
    }

    func loadMoreActivity() async {
        guard let agent = selected, let reader = client, let details = detailsByAgent[agent.id],
              let cursor = details.activityCursor, !details.isLoadingMoreActivity, details.activity.value != nil else { return }
        let current = generation
        let epoch = details.refreshEpoch
        details.isLoadingMoreActivity = true
        defer { details.isLoadingMoreActivity = false }
        do {
            let page = try await reader.activity(for: agent, cursor: cursor)
            guard current == generation, epoch == details.refreshEpoch, let shown = details.activity.value else { return }
            let known = Set(shown.map(\.id))
            details.activity = .loaded(DotsProjection.sortedActivity(shown + page.items.filter { !known.contains($0.id) }))
            details.activityCursor = page.cursor
        } catch {
            if current == generation { _ = detailFailure(error, provider: agent.provider) }
        }
    }

    private func detailFailure(_ error: Error, provider: PersonalAgentProviderID) -> PersonalAgentFailure {
        let failure = error as? PersonalAgentFailure ?? .network
        if failure == .accountChanged || failure == .signInRequired { accept(failure, provider: provider) }
        return failure
    }

    func startOutputs() {
        guard let (outputs, agent, reader, isCurrent) = currentOutputs() else { return }
        outputs.start(reader: reader, agent: agent, conversationBefore: conversation?.before, isCurrent: isCurrent,
                      failed: { [weak self] in _ = self?.detailFailure($0, provider: agent.provider) })
    }

    func readEarlierOutputs() {
        guard let (outputs, agent, reader, isCurrent) = currentOutputs() else { return }
        outputs.readEarlier(reader: reader, agent: agent, conversationBefore: conversation?.before, isCurrent: isCurrent,
                            failed: { [weak self] in _ = self?.detailFailure($0, provider: agent.provider) })
    }

    func retryOutputs() {
        guard let (outputs, agent, reader, isCurrent) = currentOutputs() else { return }
        outputs.retry(reader: reader, agent: agent, conversationBefore: conversation?.before, isCurrent: isCurrent,
                      failed: { [weak self] in _ = self?.detailFailure($0, provider: agent.provider) })
    }

    private func currentOutputs() -> (PersonalAgentOutputs, PersonalAgent, any PersonalAgentClient, @MainActor () -> Bool)? {
        guard let agent = selected, let reader = client, let details = detailsByAgent[agent.id],
              let outputs = details.outputs else { return nil }
        let current = generation
        let isCurrent: @MainActor () -> Bool = { [weak self, weak details, weak outputs] in
            guard let self, let details, let outputs, !Task.isCancelled else { return false }
            return self.generation == current && self.selectedID == agent.id
                && self.detailsByAgent[agent.id] === details && details.outputs === outputs
        }
        return (outputs, agent, reader, isCurrent)
    }

    func download(_ file: PersonalAgentRemoteFile, for identity: PersonalAgentIdentity) async throws -> PersonalAgentDownload {
        guard let agent = selected, agent.id == identity, let client else { throw PersonalAgentFailure.stopped }
        let current = generation
        do {
            let value = try await client.outputFile(file, for: agent)
            guard current == generation, selectedID == identity else { throw PersonalAgentFailure.stopped }
            return value
        } catch let error as DotsRemoteFileError {
            throw error.failure
        } catch {
            if current == generation { _ = detailFailure(error, provider: agent.provider) }
            throw error
        }
    }

    func startThreads() {
        guard let agent = selected, let reader = client, let details = detailsByAgent[agent.id],
              let list = details.threads, !list.started else { return }
        list.started = true
        let current = generation
        Task {
            do {
                let values = try await PersonalAgentThreads.read(from: reader, agent: agent)
                if current == generation, details.threads === list { list.state = .loaded(values) }
            } catch {
                if current == generation, details.threads === list { list.state = .failed(detailFailure(error, provider: agent.provider)) }
            }
        }
    }

    func openThread(_ id: String) {
        guard let agent = selected, let thread = detailsByAgent[agent.id]?.threads?.tasks.first(where: { $0.id == id })
        else { return }
        if let open = activityReading, open.agentID == agent.id, open.activity.id == id { return }
        closeActivity()
        let reading = PersonalAgentActivityReading(agentID: agent.id, activity: thread.activity, isBoundThread: true)
        activityReading = reading
        startActivity(reading)
    }

    private func cancelOutputs() {
        for details in detailsByAgent.values { details.outputs?.cancel() }
    }

    func openActivity(_ id: String) {
        guard let agent = selected, let details = detailsByAgent[agent.id],
              let activity = details.activity.value?.first(where: { $0.id == id }) else { return }
        if let open = activityReading, open.agentID == agent.id, open.activity.id == id { return }
        closeActivity()
        let reading = PersonalAgentActivityReading(agentID: agent.id, activity: activity)
        activityReading = reading
        startActivity(reading)
    }

    func closeActivity() {
        activityReading?.cancel()
        activityReading = nil
    }

    func reloadActivity() {
        guard let reading = activityReading else { return }
        reading.cancel()
        reading.history = PersonalAgentActivityHistory(threadID: reading.activity.id)
        startActivity(reading)
    }

    func loadEarlierActivityTurns() {
        guard let (reading, agent, reader) = currentActivity(), !reading.history.isLoadingEarlierTurns,
              let cursor = reading.history.state.thread?.turnsNextCursor else { return }
        reading.history.isLoadingEarlierTurns = true
        reading.history.earlierTurnsFailure = nil
        runActivity(reading) { [weak self] isCurrent in
            do {
                let page = try await reading.turns(after: cursor, from: reader, for: agent)
                guard isCurrent() else { return }
                reading.history.isLoadingEarlierTurns = false
                let added = try reading.history.apply(turns: page, after: cursor)
                self?.readFirstItems(of: added, in: reading, agent: agent, reader: reader)
            } catch {
                guard isCurrent() else { return }
                reading.history.isLoadingEarlierTurns = false
                reading.history.earlierTurnsFailure = self?.detailFailure(error, provider: agent.provider)
            }
        }
    }

    func loadActivityItems(of turnID: String) {
        guard let (reading, agent, reader) = currentActivity(), !reading.history.loadingItems.contains(turnID) else { return }
        let next = reading.history.itemsToRead(of: turnID)
        guard next.more else { return }
        runActivity(reading) { [weak self] isCurrent in
            await self?.readItems(of: turnID, after: next.cursor, in: reading, agent: agent, reader: reader, isCurrent: isCurrent)
        }
    }

    func retryActivityItems() {
        guard let reading = activityReading else { return }
        for turnID in reading.history.turns.map(\.id) where reading.history.itemFailures[turnID] != nil {
            loadActivityItems(of: turnID)
        }
    }

    private func startActivity(_ reading: PersonalAgentActivityReading) {
        guard let (_, agent, reader) = currentActivity() else { return }
        runActivity(reading) { [weak self] isCurrent in
            do {
                let thread = try await reading.thread(from: reader, for: agent)
                guard isCurrent() else { return }
                let page = try await reading.turns(after: nil, from: reader, for: agent)
                guard isCurrent() else { return }
                var history = reading.history
                history.begin(thread)
                let added = try history.apply(turns: page, after: nil)
                reading.history = history
                self?.readFirstItems(of: added, in: reading, agent: agent, reader: reader)
            } catch {
                guard isCurrent() else { return }
                let failure = self?.detailFailure(error, provider: agent.provider) ?? .network
                reading.history.phase = failure == .missing ? .missing : .failed(failure)
            }
        }
    }

    private func readFirstItems(of turnIDs: [String], in reading: PersonalAgentActivityReading, agent: PersonalAgent,
                                reader: any PersonalAgentClient) {
        for turnID in turnIDs.reversed() {
            runActivity(reading) { [weak self] isCurrent in
                await self?.readItems(of: turnID, after: nil, in: reading, agent: agent, reader: reader, isCurrent: isCurrent)
            }
        }
    }

    private func readItems(of turnID: String, after cursor: String?, in reading: PersonalAgentActivityReading,
                           agent: PersonalAgent, reader: any PersonalAgentClient,
                           isCurrent: @escaping @MainActor () -> Bool) async {
        guard isCurrent(), !reading.history.loadingItems.contains(turnID) else { return }
        reading.history.loadingItems.insert(turnID)
        do {
            let page = try await reading.items(of: turnID, after: cursor, from: reader, for: agent)
            guard isCurrent() else { return }
            var history = reading.history
            history.loadingItems.remove(turnID)
            try history.apply(items: page, of: turnID, after: cursor)
            reading.history = history
        } catch {
            guard isCurrent() else { return }
            reading.history.loadingItems.remove(turnID)
            reading.history.itemFailures[turnID] = detailFailure(error, provider: agent.provider)
        }
    }

    private func currentActivity() -> (PersonalAgentActivityReading, PersonalAgent, any PersonalAgentClient)? {
        guard let reading = activityReading, let agent = selected, agent.id == reading.agentID,
              let reader = client else { return nil }
        return (reading, agent, reader)
    }

    private func runActivity(_ reading: PersonalAgentActivityReading,
                             _ body: @escaping @MainActor (_ isCurrent: @escaping @MainActor () -> Bool) async -> Void) {
        let current = generation
        let isCurrent: @MainActor () -> Bool = { [weak self, weak reading] in
            guard let self, let reading, !Task.isCancelled else { return false }
            return self.generation == current && self.activityReading === reading && self.selectedID == reading.agentID
        }
        reading.tasks.removeAll { $0.isCancelled }
        reading.tasks.append(Task { await body(isCurrent) })
    }

    private func loadAvatars(_ values: [PersonalAgent], from reader: any PersonalAgentClient, generation current: Int) {
        avatarTask?.cancel()
        let wanted = values.compactMap { agent in agent.avatar.map { (agent, AvatarKey(identity: agent.id, version: $0.version)) } }
        avatarTask = Task { [weak self] in
            for (agent, key) in wanted {
                guard let self, self.generation == current, !Task.isCancelled else { return }
                guard self.avatarData[key] == nil, !self.unavailableAvatars.contains(key) else { continue }
                do {
                    let data = try await reader.avatar(for: agent)
                    guard self.generation == current, !Task.isCancelled else { return }
                    self.avatarData[key] = data
                    self.readings?.noteAvatar(data, of: agent, source: self.readingSource(agent.provider))
                } catch {
                    guard self.generation == current else { return }
                    self.unavailableAvatars.insert(key)
                }
            }
            await self?.loadSpriteSheets(values, from: reader, generation: current)
        }
    }

    private static func endsTheLogin(_ error: Error) -> Bool {
        let failure = error as? PersonalAgentFailure
        return failure == .accountChanged || failure == .signInRequired
    }

    private func loadSpriteSheets(_ values: [PersonalAgent], from reader: any PersonalAgentClient, generation current: Int) async {
        var looked = Set<String>()
        for agent in values {
            guard let id = agent.petID, case let key = agent.provider.scoped(id), looked.insert(key).inserted else { continue }
            let pet: PersonalAgentPet?
            do { pet = try await reader.pet(id, for: agent) } catch {
                guard generation == current, !Task.isCancelled else { return }
                if Self.endsTheLogin(error) { return accept(error, provider: agent.provider) }
                continue
            }
            guard generation == current, !Task.isCancelled else { return }
            guard let pet else {
                if spriteSheets[key] != nil { spriteSheets[key] = nil }
                readings?.noteSheet(nil, pet: id, of: agent, source: readingSource(agent.provider))
                continue
            }
            let version = key + "|" + pet.version
            guard spriteSheets[key]?.version != pet.version else { continue }
            spriteSheets[key] = nil
            guard !unavailableSprites.contains(version) else { continue }
            do {
                let data = try await reader.spriteSheet(pet, for: agent)
                guard generation == current, !Task.isCancelled else { return }
                let sheet = PersonalAgentSpriteSheet(data: data, version: pet.version)
                spriteSheets[key] = sheet
                readings?.noteSheet(sheet, pet: id, of: agent, source: readingSource(agent.provider))
            } catch {
                guard generation == current else { return }
                if Self.endsTheLogin(error) { return accept(error, provider: agent.provider) }
                unavailableSprites.insert(version)
            }
        }
    }

    func disconnect() async {
        let old = detach()
        await old?.stop()
    }

    func fileTarget() -> PersonalAgentFileTarget? {
        guard client != nil, let agent = selected, let state = conversation, state.allowsAttachments,
              agent.capabilities.contains(.attachments) else { return nil }
        let draft = state.draft
        return .init(agent: agent, draft: draft, generation: generation)
    }

    @discardableResult
    func attach(_ sources: [PersonalAgentFileSource], to target: PersonalAgentFileTarget) async -> Bool {
        await attach(to: target) { await $0.addFiles(sources) }
    }

    @discardableResult
    func attachImage(to target: PersonalAgentFileTarget, encode: @escaping @Sendable () -> Data?) async -> Bool {
        await attach(to: target) { await $0.addImage(name: "image.png", mimeType: "image/png", encode: encode) }
    }

    private func attach(to target: PersonalAgentFileTarget, _ add: (PersonalAgentDraft) async -> [UUID]) async -> Bool {
        guard target.generation == generation else {
            target.draft.editor.refuseAttachment(L10n.string("The connection was renewed before this was attached. Add it again."))
            return false
        }
        let added = await add(target.draft)
        for id in added {
            if target.generation == generation { startUpload(id, in: target.draft, for: target.agent) }
            else { target.draft.setState(id, .failed(.uploadInterrupted)) }
        }
        return target.draft.editor.attachmentNotice == nil
    }

    func retryUploads() {
        guard let agent = selected, let state = conversation, state.allowsAttachments,
              agent.capabilities.contains(.attachments) else { return }
        let draft = state.draft
        guard draft.pending == nil, !draft.isSending else { return }
        for file in draft.files where file.failure != nil { startUpload(file.id, in: draft, for: agent) }
    }

    func removeFile(_ id: UUID) {
        guard let draft = conversation?.draft, draft.pending == nil, !draft.isSending else { return }
        uploads.removeValue(forKey: id)?.cancel()
        draft.removeFile(id)
    }

    private func startUpload(_ id: UUID, in draft: PersonalAgentDraft, for agent: PersonalAgent) {
        guard let reader = client else { return draft.setState(id, .failed(.uploadInterrupted)) }
        let current = generation
        let previous = uploadQueues[ObjectIdentifier(draft)]
        let preparer = preparer
        draft.setState(id, .queued)
        let task = Task { [weak self] in
            await previous?.value
            guard let self, let file = draft.file(id), file.state == .queued else { return }
            guard !Task.isCancelled, generation == current else { return draft.setState(id, .failed(.uploadInterrupted)) }
            draft.setState(id, .uploading)
            do {
                let prepared = try await preparer.prepare(file.copy, name: file.name, mimeType: file.mimeType)
                guard PersonalAgentFileRules.accepts(size: prepared.data.count) else { throw PersonalAgentFailure.attachmentLimit }
                try Task.checkCancellation()
                let uploaded = try await reader.upload(prepared, to: agent)
                guard !Task.isCancelled, generation == current else { throw CancellationError() }
                draft.setState(id, .uploaded(uploaded))
            } catch {
                let failure = error as? PersonalAgentFailure
                if Task.isCancelled || generation != current || error is CancellationError
                    || failure == .accountChanged || failure == .signInRequired || failure == .stopped {
                    draft.setState(id, .failed(.uploadInterrupted))
                } else {
                    let known: Set<PersonalAgentFailure> = [.attachmentLimit, .filePreparation, .uploadFailed, .attachmentsNotAllowed]
                    draft.setState(id, .failed(failure.flatMap { known.contains($0) ? $0 : nil } ?? .uploadFailed))
                }
                if generation == current, let failure, failure == .accountChanged || failure == .signInRequired {
                    accept(failure, provider: agent.provider)
                }
            }
        }
        uploads[id] = task
        uploadQueues[ObjectIdentifier(draft)] = task
    }

    @discardableResult
    func send(_ text: String, to id: PersonalAgentIdentity) async -> Bool {
        await select(id)
        guard let draft = conversations[id]?.draft else { return false }
        let isEmpty = draft.pending == nil && !draft.isSending && !draft.isAddingFiles && draft.files.isEmpty
            && draft.editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard selectedID == id, isEmpty else {
            draft.editor.text += draft.editor.text.isEmpty ? text : "\n\n" + text
            return false
        }
        draft.editor.text = text
        await send()
        return true
    }

    func send(saying words: String? = nil) async {
        guard let agent = selected, let reader = client, let state = conversation else { return }
        let current = generation
        let draft = state.draft
        var intended: PersonalAgentDraft.Intended?
        if draft.pending == nil {
            guard !draft.isSending, !draft.isAddingFiles else { return }
            let pressed = draft.intended(replyingTo: state.replies.focus?.target, saying: words)
            intended = pressed
            if pressed.reply != nil, !state.allowsReplies || !agent.capabilities.contains(.replies) {
                draft.failure = .repliesNotAllowed
                return
            }
            if !pressed.files.isEmpty, !state.allowsAttachments || !agent.capabilities.contains(.attachments) {
                draft.failure = .attachmentsNotAllowed
                return
            }
            draft.editor.startSending(pressed.text.trimmingCharacters(in: .whitespacesAndNewlines))
            if pressed.files.contains(where: { draft.file($0)?.isInProgress == true }) {
                draft.isSending = true
                draft.waitsForUploads = true
                draft.failure = nil
                await draft.uploadsSettled()
                draft.isSending = false
                draft.waitsForUploads = false
                guard current == generation, !Task.isCancelled else { return }
            }
            if pressed.files.contains(where: { draft.file($0)?.uploaded == nil }) {
                draft.failure = .attachmentsIncomplete
                return
            }
        }
        let retry = draft.pending != nil
        guard let submission = draft.prepare(intended) else { return }
        draft.isSending = true
        draft.failure = nil
        var refreshAfterSend = false
        let epoch = state.replies.beginRead()
        do {
            var message = try await reader.send(submission, to: agent)
            if message.replyToMessageID == nil, let target = submission.replyTarget { message.replyToMessageID = target.messageID }
            draft.accepted(submission.requestID)
            if current == generation {
                state.sentMessages = DotsProjection.merge(state.sentMessages, with: [message], older: false)
                state.replies.noteSent(message, epoch: epoch)
                if submission.replyTarget == nil { state.anchor = message.id }
                reconcileReplies(state)
                refreshAfterSend = selectedID == agent.id
            }
        } catch {
            let failure = error as? PersonalAgentFailure ?? .deliveryUnknown
            if draft.pending?.requestID == submission.requestID { draft.failed(failure, retry: retry) }
            if current == generation { reconcileReplies(state) }
            if current == generation, failure == .accountChanged || failure == .signInRequired { accept(failure, provider: agent.provider) }
        }
        draft.isSending = false
        if current == generation, draft.pending?.requestID == submission.requestID { reconcileReplies(state) }
        if refreshAfterSend, current == generation, selectedID == agent.id {
            if state.isLoading { pendingRefresh = true }
            else { await refreshConversation() }
        }
    }

    func download(_ attachment: PersonalAgentAttachment, for identity: PersonalAgentIdentity) async throws -> PersonalAgentDownload {
        guard let agent = selected, agent.id == identity, let client else { throw PersonalAgentFailure.stopped }
        let current = generation
        let value = try await client.download(attachment, for: agent)
        guard current == generation, selectedID == identity else { throw PersonalAgentFailure.stopped }
        return value
    }

    private func detach() -> PersonalAgentRouter? {
        generation += 1
        thumbnailStore?.forgetFailures()
        uploads.values.forEach { $0.cancel() }
        uploads = [:]
        uploadQueues = [:]
        closeActivity()
        cancelOutputs()
        events?.cancel()
        events = nil
        revealRefresh?.cancel()
        revealRefresh = nil
        stopObserving()
        avatarTask?.cancel()
        avatarTask = nil
        pendingRefresh = false
        isLoading = false
        isReconnecting = false
        for state in conversations.values {
            state.close()
            state.isLoading = false
            state.loadID = nil
            for thread in state.replies.threads.values {
                thread.isLoadingOlder = false
                thread.olderLoad = nil
                thread.latestLoad = nil
                thread.wantsLatest = false
            }
        }
        let old = client
        client = nil
        return old
    }

    func forgetReadings() {
        clear()
        sourceKey = nil
    }

    func showUnavailable(_ failure: PersonalAgentFailure) {
        clear()
        self.failure = failure
    }

    private func clear() {
        conversations.values.forEach { $0.close() }
        stopObserving()
        resumedSinceRead = []
        closeActivity()
        cancelOutputs()
        agents = []
        selectedID = nil
        reportShown()
        conversations = [:]
        detailsByAgent = [:]
        avatarData = [:]
        unavailableAvatars = []
        spriteSheets = [:]
        unavailableSprites = []
        thumbnailStore = nil
        keptAccounts = [:]
        lastConnectAttemptAt = nil
        hasLoaded = false
        failure = nil
        providerFailures = [:]
    }

    func accept(_ error: Error, provider: PersonalAgentProviderID? = nil) {
        let value = error as? PersonalAgentFailure ?? .network
        let endsLogin = value == .accountChanged || value == .signInRequired
        if providerIDs.count > 1, let scope = provider {
            providerFailures[scope] = value
            if endsLogin {
                if !draftSourceKey.isEmpty { readings?.forget(source: readingSource(scope)) }
                remove(scope)
            } else {
                let marked = agents.map { $0.provider == scope ? $0.with(connection: .offline) : $0 }
                if marked != agents { agents = marked }
            }
            if providerIDs.allSatisfy({ providerFailures[$0] != nil }) {
                failure = providerIDs.first.flatMap { providerFailures[$0] } ?? value
            }
            return
        }
        acceptAll(value)
    }

    private func acceptAll(_ error: Error) {
        let value = error as? PersonalAgentFailure ?? .network
        if value == .accountChanged || value == .signInRequired {
            if !draftSourceKey.isEmpty {
                (providerIDs.isEmpty ? [.dots] : providerIDs).forEach { readings?.forget(source: readingSource($0)) }
            }
            revealRefresh?.cancel()
            revealRefresh = nil
            keptAccounts = [:]
            stopObserving()
            closeActivity()
            cancelOutputs()
            agents = []
            selectedID = nil
            reportShown()
            conversations.values.forEach { $0.close() }
            conversations = [:]
            detailsByAgent = [:]
            avatarData = [:]
            unavailableAvatars = []
            spriteSheets = [:]
            unavailableSprites = []
            thumbnailStore = nil
        }
        failure = value
    }

    #if DEBUG
    func useFixture(agents: [PersonalAgent], messages: [PersonalAgentMessage]) {
        self.agents = agents
        selectedID = agents.first?.id
        hasLoaded = true
        if let selectedID {
            let state = PersonalAgentConversation()
            state.messages = messages
            state.loaded = true
            state.hasCompleteTail = true
            conversations[selectedID] = state
            reconcileReplies(state)
            if let agent = selected { syncInputRequests(state, agent: agent) }
        }
    }
    #endif
}
