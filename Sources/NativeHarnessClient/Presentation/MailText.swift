import Foundation

enum MailText {
    static func handoff(_ thread: MailThread, account: MailAccount, accounts: [MailAccount] = []) -> String {
        let sender = thread.summary.senders.first.map(MailComposition.formatted) ?? ""
        var reader = account
        var id = thread.summary.id.threadID
        if account.provider == .imap, let gmailID = thread.gmailThreadID,
           let gmail = accounts.first(where: { $0.provider == .gmail && $0.address.caseInsensitiveCompare(account.address) == .orderedSame }) {
            reader = gmail
            id = gmailID
        }
        let isThread = reader.provider == .gmail
        if !isThread { id = thread.messages.last { !$0.isDraft }?.id ?? id }
        let tool = isThread ? "get_thread" : "get_message"
        let reads = reader.connectorSlug.map { "`\($0)_\(tool)`" } ?? reader.serviceName
        let reference = L10n.format(isThread ? "Mail handoff %@ %@ %@" : "Mail handoff message %@ %@ %@",
                                    reader.address, id, reads)
        return [L10n.format("Mail subject %@", subject(thread.summary.subject)),
                L10n.format("Mail from %@", sender),
                reference]
            .joined(separator: "\n") + "\n\n"
    }

    static func senders(_ thread: MailThreadSummary, me: String? = nil) -> String {
        let names = thread.senders.prefix(2).map { name($0, me: me) }.joined(separator: ", ")
        return thread.messageCount > 1 ? "\(names) (\(thread.messageCount))" : names
    }

    static func name(_ address: MailAddress, me: String?) -> String {
        if let me, address.address.caseInsensitiveCompare(me) == .orderedSame { return L10n.string("Mail me") }
        return address.displayName
    }

    static func subject(_ subject: String) -> String {
        let trimmed = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L10n.string("(No subject)") : trimmed
    }

    static func recipients(of message: MailMessage, me: String?) -> String {
        let names = { (addresses: [MailAddress]) in addresses.map { name($0, me: me) }.joined(separator: ", ") }
        let to = L10n.format("Mail to %@", names(message.to))
        guard !message.cc.isEmpty else { return to }
        return to + "  " + L10n.format("Mail cc %@", names(message.cc))
    }

    static func count(_ count: Int, in role: MailFolderRole?) -> String? {
        count > 0 ? L10n.format(role == .drafts ? "%lld drafts" : "%lld unread", count) : nil
    }

    static func title(of kind: MailComposition.Kind) -> String {
        switch kind {
        case .new: L10n.string("New message")
        case .reply: L10n.string("Mail reply")
        case .replyAll: L10n.string("Mail reply all")
        case .forward: L10n.string("Mail forward")
        }
    }

    static func listTime(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                              to: calendar.startOfDay(for: now)).day, days < 7, days > 0 {
            return days == 1 ? L10n.string("Yesterday") : date.formatted(.dateTime.weekday(.abbreviated))
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .numeric, time: .omitted)
    }

    static func messageTime(_ date: Date) -> String {
        date.formatted(.dateTime.year().month(.abbreviated).day().weekday(.abbreviated).hour().minute())
    }
}
