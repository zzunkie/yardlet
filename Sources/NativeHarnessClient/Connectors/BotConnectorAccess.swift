import Foundation

struct BotConnectorAccess: Equatable, Sendable {
    var access: BotAccess

    static let mailServices: Set<LocalConnectorService> = [.gmail, .outlookMail, .imapMail]
    static let calendarServices: Set<LocalConnectorService> = [.googleCalendar, .outlookCalendar, .appleCalendar]
    static let inviteServices: Set<LocalConnectorService> = [.googleCalendar, .outlookCalendar]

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
    func waitForBotTools(for context: ConnectorToolContext) async {
        guard let taskID = context.taskID, let scope = context.scope, scope.bot != nil else { return }
        await waitForInitialWorkspaceTools(for: taskID, scope: scope)
    }

    func botDraftAccounts(for context: ConnectorToolContext, kind: BotAccessKind) -> [String] {
        botDraftRecords(for: context, kind: kind).map { $0.account ?? $0.name }
    }

    func botMailChannel(for context: ConnectorToolContext, account: String) -> BotMailChannel? {
        guard let record = botDraftRecord(for: context, kind: .mail, account: account),
              let address = record.account else { return nil }
        switch record.localService {
        case .gmail?:
            let mail = MailAccount(id: record.credentialID, address: address, provider: .gmail)
            let api = GmailAPI(base: environment.google.gmailAPI, session: accountSession(for: record))
            return BotMailChannel(accountID: mail.id, transport: GmailMailTransport(api: api, account: mail))
        case .outlookMail?:
            let mail = MailAccount(id: record.credentialID, address: address, provider: .outlook)
            let api = GraphAPI(base: environment.microsoft.graph, session: accountSession(for: record))
            return BotMailChannel(accountID: mail.id, transport: OutlookMailTransport(api: api, account: mail))
        case .imapMail?:
            guard let session = imapSession(record) else { return nil }
            let mail = MailAccount(id: record.id, address: address, provider: .imap, service: record.name)
            return BotMailChannel(accountID: mail.id, transport: IMAPMailTransport(session: session, account: mail))
        default:
            return nil
        }
    }

    func botInviter(for context: ConnectorToolContext, account: String) -> (any BotInviteSending)? {
        guard let record = botDraftRecord(for: context, kind: .calendar, account: account) else { return nil }
        switch record.localService {
        case .googleCalendar?:
            let rest = GoogleREST(base: environment.google.calendarAPI, session: accountSession(for: record))
            return GoogleCalendarInviter(api: GoogleCalendarAPI(rest: rest), zone: environment.timeZone())
        case .outlookCalendar?:
            let graph = GraphAPI(base: environment.microsoft.graph, session: accountSession(for: record))
            return OutlookCalendarInviter(api: OutlookCalendarAPI(graph: graph))
        default:
            return nil
        }
    }

    private func botDraftRecord(for context: ConnectorToolContext, kind: BotAccessKind,
                                account: String) -> ConnectorRecord? {
        botDraftRecords(for: context, kind: kind).first {
            ($0.account ?? $0.name).caseInsensitiveCompare(account) == .orderedSame
        }
    }

    private func botDraftRecords(for context: ConnectorToolContext, kind: BotAccessKind) -> [ConnectorRecord] {
        guard let bot = context.scope?.bot, bot.access.allows(kind) else { return [] }
        var seen: Set<String> = []
        return connectors.filter { record in
            let account = record.account ?? record.name
            return record.googleAgentDisabled != true && record.status == .connected
                && BotConnectorAccess.kind(of: record.localService) == kind && bot.allows(record)
                && (kind != .calendar || record.localService.map(BotConnectorAccess.inviteServices.contains) == true)
                && state(of: record, inTask: context.taskID, scope: context.scope) == .on
                && seen.insert(account.lowercased()).inserted
        }
    }
}
