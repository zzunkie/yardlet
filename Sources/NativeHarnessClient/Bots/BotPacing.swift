import Foundation

enum BotUsageCategory: String, CaseIterable, Equatable, Sendable {
    case chat
    case schedule
    case tidy

    static func of(_ kind: BotWork.Kind) -> BotUsageCategory {
        switch kind {
        case .person, .completedWork, .draftOutcome, .call: .chat
        case .promise, .missedPromises, .event, .schedule: .schedule
        }
    }
}

protocol BotQuotaAdvisor: Sendable {
    func fractionLeft(for target: BotTarget) async -> Double?
}

struct BotUnreadQuota: BotQuotaAdvisor {
    func fractionLeft(for target: BotTarget) async -> Double? { nil }
}

enum BotPacing {
    static func allows(_ category: BotUsageCategory, left: Double?) -> Bool {
        guard let left else { return true }
        switch category {
        case .chat: return true
        case .schedule: return left > BotLimits.wakesPauseAtLeft
        case .tidy: return left > BotLimits.cleanupPausesAtLeft
        }
    }

    static func allows(_ category: BotUsageCategory, on target: BotTarget, advisor: any BotQuotaAdvisor) async -> Bool {
        guard category != .chat else { return true }
        return allows(category, left: await advisor.fractionLeft(for: target))
    }
}

enum BotUnattended {
    static func runs(_ trigger: BotTrigger, on capabilities: HarnessBotCapabilities?) -> Bool {
        guard trigger.isEnabled else { return false }
        return capabilities?.unattendedRunsConfirmed == true || explicitlyOn(trigger)
    }

    static func cleansUp(_ document: BotDefinitionDocument, on capabilities: HarnessBotCapabilities?) -> Bool {
        guard document.definition.memoryCleanup == .daily, capabilities?.closesEveryWayOut == true else { return false }
        return capabilities?.unattendedRunsConfirmed == true || explicitCleanup(document.root)
    }

    static func speaksFirst(_ document: BotDefinitionDocument) -> Bool {
        document.definition.speaksFirst != .never
    }

    static func document(_ botID: String, in store: BotStateStore) -> BotDefinitionDocument? {
        guard let revision = try? store.activeRevision(botID: botID),
              case let .success(document) = BotDefinitionDocument.parse(revision.snapshot.definitionText) else { return nil }
        return document
    }

    static func speaksFirst(_ botID: String, in store: BotStateStore) -> Bool {
        document(botID, in: store).map(speaksFirst) ?? true
    }

    static func explicitlyOn(_ trigger: BotTrigger) -> Bool {
        trigger.isEnabled && trigger.node["enabled"]?.scalar?.bool == true
    }

    static func explicitCleanup(_ root: BotYAMLNode) -> Bool {
        guard let value = root["memory_cleanup"] else { return false }
        return value.string == BotMemoryCleanup.daily.rawValue || value.scalar?.bool == true
    }
}

enum BotEventTriggers {
    static func registrations(actor: String, definition: BotDefinition,
                              capabilities: HarnessBotCapabilities?) -> [EventWatchRegistration] {
        let access = BotAccess(definition)
        return definition.events.enumerated().compactMap { index, trigger in
            guard BotUnattended.runs(trigger, on: capabilities), let spec = spec(trigger, access: access) else { return nil }
            return EventWatchRegistration(actor: actor, name: trigger.name ?? "event \(index + 1)", spec: spec)
        }
    }

    static func spec(_ trigger: BotTrigger, access: BotAccess) -> EventWatchSpec? {
        guard let kind = EventWatchKind(rawValue: trigger.when.trimmingCharacters(in: .whitespaces).lowercased()) else {
            return nil
        }
        let node = trigger.node
        func text(_ key: String) -> String? {
            node[key]?.string.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        switch kind {
        case .mail, .calendar:
            let accessKind: BotAccessKind = kind == .mail ? .mail : .calendar
            let grant = access.grant(accessKind)
            let account = text("account") ?? (grant.names.count == 1 ? grant.names.first : nil)
            guard access.allows(accessKind), grant.isAll || account.map({ access.allows(accessKind, named: [$0]) }) == true
            else { return nil }
            return EventWatchSpec(kind: kind, account: account)
        case .pullRequest, .issue, .check:
            guard let repository = text("repository"), GitHubEventSource.isRepository(repository),
                  access.allows(.projects) else { return nil }
            return EventWatchSpec(kind: kind, repository: repository, branch: kind == .check ? text("branch") : nil)
        case .webPage:
            guard access.allows(.web), let url = text("url"), WebPageEventSource.publicAddress(url) != nil else { return nil }
            return EventWatchSpec(kind: kind, url: url)
        }
    }
}
