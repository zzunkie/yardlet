import Foundation

struct BotConnectorAccess: Equatable, Sendable {
    var access: BotAccess

    static let mailServices: Set<LocalConnectorService> = [.gmail, .outlookMail, .imapMail]
    static let calendarServices: Set<LocalConnectorService> = [.googleCalendar, .outlookCalendar, .appleCalendar]

    static func kind(of service: LocalConnectorService?) -> BotAccessKind? {
        guard let service else { return nil }
        if mailServices.contains(service) { return .mail }
        if calendarServices.contains(service) { return .calendar }
        return nil
    }

    func allows(_ record: ConnectorRecord) -> Bool {
        guard let kind = Self.kind(of: record.localService) else { return false }
        return access.allows(kind, named: [record.account, record.name, record.displayName])
    }

    static let unavailable = "That account is not available to this bot."
}

extension ConnectorCenter {
    func botAccounts(for context: ConnectorToolContext, kind: BotAccessKind) -> [String] {
        guard let bot = context.scope?.bot else { return [] }
        var seen: Set<String> = []
        return connectors.compactMap { record in
            let account = record.account ?? record.name
            guard record.googleAgentDisabled != true, record.status == .connected,
                  BotConnectorAccess.kind(of: record.localService) == kind, bot.allows(record),
                  state(of: record, inTask: context.taskID, scope: context.scope) == .on,
                  seen.insert(account.lowercased()).inserted else { return nil }
            return account
        }
    }
}
