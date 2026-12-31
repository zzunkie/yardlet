import Foundation

struct MailComposition: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable { case new, reply, replyAll, forward }

    private(set) var id = UUID()

    var accountID: UUID
    var kind: Kind
    var threadID: String?
    var draftID: String?
    var to: String
    var cc: String
    var bcc: String
    var subject: String
    var body: String
    var replyToMessageID: String?
    var inReplyTo: String?
    var references: String?
    var attachments: [URL]
    var forwardedMessageID: String?
    var keepsDraftFiles = false
    var originalFiles: [String]?
    var savedFiles: [URL]?

    init(accountID: UUID, kind: Kind = .new, threadID: String? = nil, draftID: String? = nil, to: String = "",
         cc: String = "", bcc: String = "", subject: String = "", body: String = "", inReplyTo: String? = nil,
         references: String? = nil, attachments: [URL] = [], forwardedMessageID: String? = nil) {
        self.accountID = accountID
        self.kind = kind
        self.threadID = threadID
        self.draftID = draftID
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.body = body
        self.inReplyTo = inReplyTo
        self.references = references
        self.attachments = attachments
        self.forwardedMessageID = forwardedMessageID
    }

    var content: [String] {
        [accountID.uuidString, to, cc, bcc, subject, body] + attachments.map(\.path)
    }

    var threadKey: MailThreadKey? { threadID.map { MailThreadKey(accountID: accountID, threadID: $0) } }

    var carriesFiles: Bool { keepsDraftFiles || forwardedMessageID != nil }

    func originals<File>(among held: [File], named name: (File) -> String) -> [File] {
        guard let originalFiles, held.count > originalFiles.count else { return held }
        var wanted = originalFiles
        var kept: [Int] = []
        for index in held.indices.reversed() {
            guard let match = wanted.firstIndex(of: name(held[index])) else { continue }
            wanted.remove(at: match)
            kept.append(index)
        }
        let added = Set((attachments + (savedFiles ?? [])).map(\.lastPathComponent))
        for index in held.indices.reversed() where !wanted.isEmpty && !kept.contains(index) && !added.contains(name(held[index])) {
            wanted.removeLast()
            kept.append(index)
        }
        return kept.sorted().map { held[$0] }
    }

    static func answering(_ message: MailMessage, in thread: MailThread, as kind: Kind, from account: MailAccount) -> Self {
        let isMe = { (address: MailAddress) in address.address.caseInsensitiveCompare(account.address) == .orderedSame }
        func line(_ addresses: [MailAddress]) -> String {
            var seen: Set<String> = []
            return addresses.filter { !isMe($0) && seen.insert($0.address.lowercased()).inserted }
                .map(Self.formatted).joined(separator: ", ")
        }
        var composition = Self(accountID: account.id, kind: kind, threadID: thread.summary.id.threadID)
        composition.replyToMessageID = message.id
        switch kind {
        case .new:
            return composition
        case .reply, .replyAll:
            let sender = message.replyTo.isEmpty ? [message.from] : message.replyTo
            let primary = isMe(message.from) ? message.to : sender
            composition.to = line(primary)
            if kind == .replyAll {
                let toLine = Set(primary.map { $0.address.lowercased() })
                composition.cc = line((message.to + message.cc).filter { !toLine.contains($0.address.lowercased()) })
            }
            composition.subject = prefixed(message.subject.isEmpty ? thread.summary.subject : message.subject, "Re:")
            composition.inReplyTo = message.messageID
            composition.references = [message.references, message.messageID].compactMap { $0 }.joined(separator: " ")
                .nilIfEmpty
            composition.body = "\n\n" + L10n.format("Mail quote %@ %@", MailText.messageTime(message.date),
                                                    formatted(message.from)) + "\n"
                + message.text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
        case .forward:
            composition.subject = prefixed(message.subject.isEmpty ? thread.summary.subject : message.subject, "Fwd:")
            composition.forwardedMessageID = message.id
            composition.originalFiles = message.attachments.map(\.name)
            var header = ["---------- " + L10n.string("Forwarded message") + " ----------",
                          L10n.format("Mail from %@", formatted(message.from)),
                          L10n.format("Mail date %@", MailText.messageTime(message.date)),
                          L10n.format("Mail subject %@", message.subject),
                          L10n.format("Mail to %@", message.to.map(Self.formatted).joined(separator: ", "))]
            if !message.cc.isEmpty { header.append(L10n.format("Mail cc %@", message.cc.map(Self.formatted).joined(separator: ", "))) }
            composition.body = "\n\n" + header.joined(separator: "\n") + "\n\n" + message.text
        }
        return composition
    }

    static func formatted(_ address: MailAddress) -> String {
        guard let name = address.name else { return address.address }
        guard name.contains(where: { ",;<>@\"".contains($0) }) else { return "\(name) <\(address.address)>" }
        return "\"\(name.replacingOccurrences(of: "\"", with: ""))\" <\(address.address)>"
    }

    static func prefixed(_ subject: String, _ prefix: String) -> String {
        let trimmed = subject.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        let known = prefix == "Re:" ? ["re:"] : ["fwd:", "fw:"]
        return known.contains(where: lower.hasPrefix) ? trimmed : "\(prefix) \(trimmed)"
    }

    static func recipients(_ field: String) -> [String] {
        MailAddressList.parse(MailAddressList.joined(field)).map { address in
            guard let name = address.name, !name.contains(where: { ",;<>@\"".contains($0) }) else { return address.address }
            return "\(name) <\(address.address)>"
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
