import Foundation

enum AccountMovePreference {
    static let key = "YardletMovesTasksToAccountsWithRoom"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

struct AutomaticAccountMove: Equatable {
    let continuesFrom: UUID?
    let assignment: AccountAssignment
}

enum AccountMoveBlocker: Equatable, CaseIterable {
    case turn
    case messages
    case shellCommand
    case request
    case edit
    case otherChange
    case agents
    case backgroundWork
}

enum AccountChange: Equatable {
    case chosen
    case automatic
    case removal(sameAccount: Bool)
}

struct AccountMoveHold: Equatable {
    enum Owner: Equatable { case person, yardlet }

    static let yardletWaitLimit: TimeInterval = 10 * 60

    let owner: Owner
    var waitsFor: AccountMoveBlocker
    let since: Date

    var deadline: Date? { owner == .yardlet ? since.addingTimeInterval(Self.yardletWaitLimit) : nil }
}

extension AppModel {
    var movesTasksToAccountsWithRoom: Bool { followedAccountMovePreference == true }

    func startAccountMoves() {
        guard accountMovePreferenceObserver == nil, !usesVisualFixture else { return }
        nonisolated(unsafe) let watched = preferences
        accountMovePreferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: watched, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.followAccountMovePreference() }
        }
        connections.onReadingsChange = { [weak self] in self?.accountReadingsChanged() }
        followAccountMovePreference()
    }

    func followAccountMovePreference() {
        let isOn = AccountMovePreference.isOn(in: preferences)
        guard isOn != followedAccountMovePreference else { return }
        followedAccountMovePreference = isOn
        if isOn {
            claudeAccountsWithRoom = nil
            accountReadingsChanged()
        } else {
            endAccountMoveLooks()
            for id in Array(continuations.automaticAccountMoves.keys) {
                continuations.cancelAccountSwitchAfterTurn(for: id, declined: false)
            }
            for (id, armed) in continuations.usageLimitAutoContinue where armed.armedBy == .accountMove {
                guard let task = store.sessions.first(where: { $0.id == id }) else { continue }
                continuations.setUsageLimitAutoContinue(false, resetsAt: armed.resetsAt, for: task)
            }
            continuations.declinedAccountMoves.removeAll()
            claudeAccountsWithRoom = nil
        }
    }

    func endAccountMoveLooks() {
        accountMoveLook?.task.cancel()
        accountMoveLook = nil
    }

    func stopFollowingAccountMoves() {
        endAccountMoveLooks()
        if let observer = accountMovePreferenceObserver { NotificationCenter.default.removeObserver(observer) }
        accountMovePreferenceObserver = nil
        connections.onReadingsChange = nil
        followedAccountMovePreference = nil
    }

    func accountReadingsChanged() {
        guard movesTasksToAccountsWithRoom else { return }
        let now = Date()
        let withRoom = Set(claudeReadings().compactMap { id, snapshot in
            AccountRouting.headroom(of: snapshot.usage, model: nil, now: now).map { $0.isNearlySpent ? nil : id } ?? nil
        })
        guard withRoom != claudeAccountsWithRoom else { return }
        claudeAccountsWithRoom = withRoom
        armAccountMoveLook(at: now)
    }

    func considerAccountMoveAfterTurn(_ id: UUID) {
        guard movesTasksToAccountsWithRoom, continuations.accountSwitchesAfterTurn[id] == nil,
              let task = store.sessions.first(where: { $0.id == id }), task.harness == .claudeCode else { return }
        if let card = limitCard(of: id), case let .usageLimit(limit) = card.content {
            Task { await moveOrWaitAfterLimit(id, card: card.id, limit: limit) }
        } else if accountHeadroom(of: task, now: Date())?.isNearlySpent == true {
            armAccountMoveLook(at: task.updatedAt.addingTimeInterval(AccountRouting.promptCacheLifetime))
        }
    }

    func armAccountMoveLook(at date: Date) {
        guard movesTasksToAccountsWithRoom else { return }
        if let look = accountMoveLook, look.at <= date { return }
        accountMoveLook?.task.cancel()
        let task = Task { [weak self] in
            await UsageLimitAutoContinue.wait(until: date)
            guard !Task.isCancelled, let self else { return }
            self.accountMoveLook = nil
            await self.lookForAccountMoves()
        }
        accountMoveLook = (date, task)
    }

    func lookForAccountMoves() async {
        guard movesTasksToAccountsWithRoom else { return }
        guard !isLookingForAccountMoves else {
            looksForAccountMovesAgain = true
            return
        }
        isLookingForAccountMoves = true
        defer {
            isLookingForAccountMoves = false
            if looksForAccountMovesAgain {
                looksForAccountMovesAgain = false
                armAccountMoveLook(at: Date())
            }
        }
        var now = Date()
        var next: Date?
        var due: [SessionRecord] = []
        for task in store.sessions where canMoveAutomatically(task)
            && accountHeadroom(of: task, now: now)?.isNearlySpent == true {
            let expires = task.updatedAt.addingTimeInterval(AccountRouting.promptCacheLifetime)
            if expires > now { next = min(next ?? expires, expires) } else { due.append(task) }
        }
        var waitsForRoom = false
        if !due.isEmpty {
            await refreshAccountReadings(of: .claudeCode)
            for listed in due {
                await refreshModelLists(forMoving: listed)
                now = Date()
                guard let task = store.sessions.first(where: { $0.id == listed.id }), task.connection == listed.connection,
                      canMoveAutomatically(task), accountHeadroom(of: task, now: now)?.isNearlySpent == true else { continue }
                let start = accountWithRoom(for: task, now: now)
                guard AccountRouting.move(.nearlySpent,
                                          cacheExpiresAt: task.updatedAt.addingTimeInterval(AccountRouting.promptCacheLifetime),
                                          hasRoomElsewhere: start != nil, now: now) == .move,
                      let start, let target = TaskAccountSwitch.target(for: start.connection, harness: task.harness) else {
                    waitsForRoom = true
                    continue
                }
                let card = continuations.usageLimitAutoContinue[task.id].flatMap { armed in
                    limitCard(of: task.id).flatMap { card -> UUID? in
                        guard case let .usageLimit(limit) = card.content, armed.waits(for: limit.resetsAt) else { return nil }
                        return card.id
                    }
                }
                await moveTask(task, to: target, as: AutomaticAccountMove(continuesFrom: card, assignment: start.assignment))
            }
        }
        if waitsForRoom, let reset = nextReset(after: now) { next = min(next ?? reset, reset) }
        if let next { armAccountMoveLook(at: next) }
    }

    private func moveOrWaitAfterLimit(_ id: UUID, card: UUID, limit: HarnessRateLimit) async {
        guard !continuations.stoppedByPerson.contains(id),
              !connections.connections(for: .claudeCode).isEmpty
                  || store.sessions.first(where: { $0.id == id })?.connection != nil else { return }
        let wasArmed = continuations.usageLimitAutoContinue[id] != nil
        await refreshAccountReadings(of: .claudeCode)
        if let task = store.sessions.first(where: { $0.id == id }) { await refreshModelLists(forMoving: task) }
        guard !continuations.stoppedByPerson.contains(id), !wasArmed || continuations.usageLimitAutoContinue[id] != nil else { return }
        guard movesTasksToAccountsWithRoom, let task = store.sessions.first(where: { $0.id == id }),
              canMoveAutomatically(task), !automaticMoveTargets(for: task).isEmpty, limitCard(of: id)?.id == card,
              continuations.usageLimitAutoContinue[id].map({ $0.armedBy != nil }) ?? true else { return }
        let now = Date()
        let start = accountWithRoom(for: task, now: now)
        let lastRequest = lastRequest(beforeLimit: card, in: id) ?? task.updatedAt
        switch AccountRouting.move(.stoppedByLimit(resetsAt: limit.resetsAt),
                                   cacheExpiresAt: lastRequest.addingTimeInterval(AccountRouting.promptCacheLifetime),
                                   hasRoomElsewhere: start != nil, now: now) {
        case .waitForReset:
            guard let resetsAt = limit.resetsAt, continuations.usageLimitAutoContinue[id]?.waits(for: resetsAt) != true,
                  resetsAt.timeIntervalSinceNow <= UsageLimitAutoContinuePreference.horizon else { return }
            continuations.setUsageLimitAutoContinue(true, resetsAt: resetsAt, armedBy: .accountMove, for: task)
        case .move:
            guard let start, let target = TaskAccountSwitch.target(for: start.connection, harness: task.harness) else { return }
            await moveTask(task, to: target, as: AutomaticAccountMove(continuesFrom: card, assignment: start.assignment))
        case .stay:
            break
        }
    }

    private func moveTask(_ task: SessionRecord, to target: ProviderConnection, as move: AutomaticAccountMove) async {
        guard move.continuesFrom == nil, settlesForAccountMove(task) else {
            continuations.moveAutomatically(task.id, to: target, as: move)
            return
        }
        do { try await changeAccount(of: task, to: target, .automatic) } catch { return }
        guard store.sessions.first(where: { $0.id == task.id })?.connection == TaskAccountSwitch.binding(for: target) else { return }
        accountAssignments.record(move.assignment, for: task.id)
    }

    func automaticAccountMoveHolds(_ move: AutomaticAccountMove, for task: SessionRecord) -> Bool {
        guard movesTasksToAccountsWithRoom else { return false }
        guard let card = move.continuesFrom else { return true }
        return limitCard(of: task.id)?.id == card
    }

    func finishAutomaticAccountMove(_ move: AutomaticAccountMove, of id: UUID) async {
        accountAssignments.record(move.assignment, for: id)
        guard let card = move.continuesFrom, limitCard(of: id)?.id == card,
              let task = store.sessions.first(where: { $0.id == id }) else { return }
        await send(HarnessUserInput(.usageLimitSwitchedAccount), to: task)
    }

    func moveExhaustedTaskIfPossible(_ task: SessionRecord, continuing card: UUID? = nil) -> Bool {
        guard movesTasksToAccountsWithRoom, canMoveAutomatically(task),
              settlesForAccountMove(task, heldMessagesGoAfter: true),
              let start = accountWithRoom(for: task, now: Date()),
              let target = TaskAccountSwitch.target(for: start.connection, harness: task.harness) else { return false }
        continuations.moveAutomatically(task.id, to: target,
            as: AutomaticAccountMove(continuesFrom: card, assignment: start.assignment))
        return continuations.accountSwitchesAfterTurn[task.id] != nil
    }

    func accountWithRoom(for task: SessionRecord, now: Date) -> AccountStart? {
        let model = Self.modelOption(task.providerOptions, harness: task.harness)
        let candidates = automaticMoveTargets(for: task).filter { mayOffer(model, $0, harness: task.harness) }
            .map { routingCandidate($0, harness: task.harness, model: model) }
        guard let pick = AccountRouting.pick(candidates, model: model, now: now), pick.basis != .nearlySpent,
              pick.choice.switchTarget != nil else { return nil }
        return AccountStart(connection: pick.choice.connection, assignment: AccountAssignment(
            choice: pick.choice, origin: .automatic, pick: pick,
            replacing: accountChoice(harness: task.harness, connection: task.connection), at: now))
    }

    private func refreshModelLists(forMoving task: SessionRecord) async {
        guard let model = Self.modelOption(task.providerOptions, harness: task.harness) else { return }
        let targets = automaticMoveTargets(for: task)
        guard !targets.isEmpty else { return }
        await refreshOldModelLists(of: task.harness, lacking: model,
                                   among: [accountChoice(harness: task.harness, connection: task.connection)] + targets)
    }

    func automaticMoveTargets(for task: SessionRecord) -> [AccountChoice] {
        usageLimitAccounts(for: task).map {
            accountChoice(harness: task.harness, connection: TaskAccountSwitch.binding(for: $0))
        }.filter {
            $0.canSelect && $0.snapshot?.state == .signedIn && connections.isInAutomaticAssignment($0)
        }
    }

    func limitCard(of id: UUID) -> TranscriptEntry? {
        heldTranscript(of: id).flatMap(UsageLimitContinuation.card(in:))
    }

    func accountHeadroom(of task: SessionRecord, now: Date) -> AccountRouting.Headroom? {
        let reading = task.connection.map { connections.snapshots[$0.id] } ?? connections.defaultSnapshots[task.harness]
        return reading.flatMap {
            AccountRouting.headroom(of: $0.usage, model: Self.modelOption(task.providerOptions, harness: task.harness), now: now)
        }
    }

    func lastRequest(beforeLimit card: UUID, in id: UUID) -> Date? {
        guard let entries = heldTranscript(of: id) else { return nil }
        for entry in entries.reversed() where entry.id != card {
            switch entry.content {
            case .assistant, .reasoning, .activity:
                return entry.recordedAt
            case let .compaction(compaction) where compaction.phase == .completed:
                return .distantPast
            default:
                continue
            }
        }
        return nil
    }

    func canMoveAutomatically(_ task: SessionRecord) -> Bool {
        task.harness == .claudeCode && continuations.accountSwitchesAfterTurn[task.id] == nil
            && !continuations.declinedAccountMoves.contains(task.id)
            && firstBlocker(of: task, among: TaskBlocker.holdingOffAutomaticMoves) == nil
    }

    private func claudeReadings() -> [String: HarnessAccountSnapshot] {
        var readings: [String: HarnessAccountSnapshot] = [:]
        readings[AccountChoice.nativeID(for: .claudeCode)] = connections.defaultSnapshots[.claudeCode]
        for connection in connections.connections(for: .claudeCode) {
            readings[connection.id] = connections.snapshots[connection.id]
        }
        return readings
    }

    private func nextReset(after now: Date) -> Date? {
        claudeReadings().values
            .compactMap { AccountRouting.headroom(of: $0.usage, model: nil, now: now) }
            .flatMap(\.windows).filter(\.isNearlySpent).compactMap(\.resetsAt).filter { $0 > now }.min()
    }
}
