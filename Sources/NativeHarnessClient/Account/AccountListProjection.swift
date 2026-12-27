import Foundation

extension AccountChoice {
    var switchTarget: ProviderConnection? {
        connection ?? TaskAccountSwitch.defaultAccount(for: harness)
    }
}

enum AccountListMode: Hashable {
    case newTask(HarnessKind)
    case switchTask(SessionRecord)
    case continueAfterLimit(SessionRecord)
    case manage

    var session: SessionRecord? {
        switch self {
        case let .switchTask(session), let .continueAfterLimit(session): session
        case .newTask, .manage: nil
        }
    }
}

enum DefaultLoginAction: Hashable {
    case signOut
    case signInWithAnotherAccount
}

@MainActor
enum AccountListProjection {
    static func harnesses(_ mode: AccountListMode, manageHarnesses: [HarnessKind] = []) -> [HarnessKind] {
        switch mode {
        case let .newTask(harness): [harness]
        case let .switchTask(session), let .continueAfterLimit(session): [session.harness]
        case .manage: manageHarnesses
        }
    }

    static func choices(_ mode: AccountListMode, store: ProviderConnectionStore,
                        manageHarnesses: [HarnessKind] = [], search: String = "") -> [AccountChoice] {
        switch mode {
        case let .newTask(harness):
            return store.choices(for: [harness])
        case let .switchTask(session), let .continueAfterLimit(session):
            let accounts = store.connections(for: session.harness).filter {
                $0.id == session.connection?.id || (store.duplicateOwners[$0.id] == nil
                    && !store.isMovingAway($0)
                    && TaskAccountSwitch.allows($0, for: session, defaultHome: store.codexDefaultHome,
                                                environment: store.defaultLoginEnvironment))
            }
            var choices = accounts.map { store.choice(for: $0.harness, connection: $0) }
            if let defaultAccount = TaskAccountSwitch.defaultAccount(for: session.harness),
               TaskAccountSwitch.allows(defaultAccount, for: session, defaultHome: store.codexDefaultHome,
                                        environment: store.defaultLoginEnvironment) {
                choices.append(store.choice(for: session.harness, connection: nil))
            }
            if case .switchTask = mode, TaskAccountSwitch.supports(session.harness),
               !choices.contains(where: { $0.connection?.id == session.connection?.id }) {
                choices.append(store.choice(for: session.harness, connection: session.connection))
            }
            return sortedByRemainingLimit(choices)
        case .manage:
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            return store.choices(for: manageHarnesses, includingMoving: true).filter {
                query.isEmpty || ($0.title + " " + $0.subtitle).localizedCaseInsensitiveContains(query)
            }
        }
    }

    static func sortedByRemainingLimit(_ choices: [AccountChoice]) -> [AccountChoice] {
        choices.enumerated().sorted { lhs, rhs in
            let left = lhs.element.remainingFraction ?? -1
            let right = rhs.element.remainingFraction ?? -1
            return left == right ? lhs.offset < rhs.offset : left > right
        }.map(\.element)
    }

    static func groups(_ choices: [AccountChoice]) -> [AccountGroup] {
        AccountGroupProjection.groups(from: choices)
    }

    static func isSelected(_ choice: AccountChoice, mode: AccountListMode, store: ProviderConnectionStore) -> Bool {
        if let session = mode.session { return choice.connection?.id == session.connection?.id }
        return !store.startsNewTasksAutomatically(for: choice.harness)
            && store.selection[choice.harness] == choice.connection?.id
    }

    static func canChoose(_ choice: AccountChoice, mode: AccountListMode) -> Bool {
        guard let session = mode.session else { return choice.canSelect }
        return choice.connection?.id != session.connection?.id && choice.canSelect && choice.snapshot?.state != .signedOut
            && (session.harness != .codex || choice.snapshot?.state == .signedIn)
    }

    static func offersConnect(_ choice: AccountChoice, mode: AccountListMode) -> Bool {
        guard choice.duplicateOf == nil, mode.session == nil else { return false }
        return choice.snapshot?.canLogin == true && (choice.needsLogin || choice.snapshot?.state == .unknown)
    }

    static func offersRenewal(_ choice: AccountChoice, mode: AccountListMode) -> Bool {
        mode == .manage && choice.duplicateOf == nil && (choice.snapshot?.state == .signedIn || choice.snapshot?.state == .paymentRequired)
            && HarnessCatalog.descriptor(for: choice.harness) != nil
            && !AccountConnectionPresentation.usesProviderLanguage(choice.harness)
    }

    static func offersRenewalOnRow(_ choice: AccountChoice, mode: AccountListMode, now: Date = Date()) -> Bool {
        offersRenewal(choice, mode: mode) && choice.snapshot?.expiryWarning(now: now) != nil
    }

    static func defaultLoginActions(_ choice: AccountChoice, mode: AccountListMode) -> [DefaultLoginAction] {
        guard mode == .manage, choice.connection == nil, choice.snapshot?.canLogout == true else { return [] }
        return AccountConnectionPresentation.usesProviderLanguage(choice.harness)
            ? [.signOut] : [.signInWithAnotherAccount, .signOut]
    }

    static func checkScope(_ mode: AccountListMode, choices: [AccountChoice], manageHarnesses: [HarnessKind] = [])
        -> (defaults: [HarnessKind], saved: [HarnessKind], connectionIDs: Set<String>?) {
        switch mode {
        case let .newTask(harness): ([harness], [harness], nil)
        case let .switchTask(session), let .continueAfterLimit(session):
            (choices.contains { $0.connection == nil } ? [session.harness] : [], [session.harness],
             Set(choices.compactMap { $0.connection?.id }))
        case .manage: (manageHarnesses, manageHarnesses, nil)
        }
    }

    static func emptyText(_ mode: AccountListMode, choices: [AccountChoice], search: String = "",
                          findsAddable: Bool = false) -> String? {
        switch mode {
        case .newTask:
            return choices.isEmpty ? L10n.string("Connect a harness to use an account.") : nil
        case let .switchTask(session), let .continueAfterLimit(session):
            guard choices.allSatisfy({ $0.connection?.id == session.connection?.id }) else { return nil }
            return noOtherAccountText(for: session.harness)
        case .manage:
            guard choices.isEmpty, search.isEmpty || !findsAddable else { return nil }
            return L10n.string(search.isEmpty ? "Connect a harness to use an account." : "No matching accounts.")
        }
    }

    static func noOtherAccountText(for harness: HarnessKind) -> String {
        L10n.string(harness == .claudeCode
            ? "No other account shares this task's conversation history."
            : "No selectable stored accounts in this task's environment.")
    }

    static func accountLine(_ choice: AccountChoice) -> String {
        var parts = [choice.connectionTitle]
        if choice.connection?.hasAutomaticName == true, choice.title == choice.harness.displayName,
           let folder = choice.folderName {
            parts.append(L10n.format("Folder %@", folder))
        }
        if let provider = choice.connection?.providerID ?? choice.snapshot?.providerID {
            parts.append(ProviderConnection.providerDisplayName(provider))
        }
        let identity = choice.identity
        if !identity.isIdentified, choice.snapshot != nil, choice.knownLabel == nil, choice.snapshot?.state != .signedOut {
            parts.append(L10n.string("Unknown account"))
        }
        if let plan = choice.snapshot?.accountPlan?.trimmingCharacters(in: .whitespacesAndNewlines), !plan.isEmpty {
            parts.append(plan)
        }
        return parts.joined(separator: " · ")
    }

    static func groupLine(_ group: AccountGroup) -> String {
        var parts: [String] = []
        if group.harnesses.count == 1, let harness = group.harnesses.first {
            parts.append(harness.displayName)
            if let provider = group.identity.providerDisplayName,
               group.identity.provider != AccountIdentityProjection.defaultProvider(for: harness) {
                parts.append(provider)
            }
        } else if let provider = group.identity.providerDisplayName {
            parts.append(provider)
        }
        let hasReading = group.choices.contains { $0.snapshot != nil && $0.snapshot?.state != .signedOut }
        if !group.identity.isIdentified, hasReading { parts.append(L10n.string("Unknown account")) }
        if let plan = group.identity.planLabel, !plan.isEmpty { parts.append(plan) }
        if parts.isEmpty { parts.append(group.harnesses.map(\.displayName).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

extension AccountChoice {
    var remainingFraction: Double? { snapshot.flatMap(ProviderConnectionStore.remainingFraction) }
}

extension ProviderConnectionStore {
    func checkList(_ mode: AccountListMode, choices: [AccountChoice], manageHarnesses: [HarnessKind] = [],
                   policy: AccountCheckPolicy = .ifStale, rechecksSubscription: Bool = false,
                   runtimeSelections: RuntimeSelectionStore) async {
        let scope = AccountListProjection.checkScope(mode, choices: choices, manageHarnesses: manageHarnesses)
        await check(defaultsOf: scope.defaults, savedOf: scope.saved, connectionIDs: scope.connectionIDs,
                    policy: policy, rechecksSubscription: rechecksSubscription, runtimeSelections: runtimeSelections)
    }
}
