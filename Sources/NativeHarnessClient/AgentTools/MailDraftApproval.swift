import Foundation
import YardletAgentTools

enum MailDraftApproval {
    static let listedAttachments = 20

    static func readsDraft(toolName: String?, labels: ConnectorToolLabels = .shared) -> Bool {
        guard let toolName, let label = labels.label(forClaudeTool: toolName) else { return false }
        switch label.localService {
        case .outlookMail?: return label.tool == OutlookMailToolCatalog.sendDraft
        case .imapMail?: return label.tool == MailAccountToolCatalog.sendDraft
        default: return false
        }
    }

    static func draft(toolName: String?, input: JSONValue, reader: MailDraftReader = .shared) async -> MailDraftPreview? {
        let prefix = "mcp__\(AgentToolEnvironment.serverName)__"
        guard let toolName, toolName.hasPrefix(prefix) else { return nil }
        var arguments: [String: ToolJSON] = [:]
        for key in ["draftId", "messageId", ConnectorToolNaming.accountArgument] {
            if let value = input[key]?.stringValue, !value.isEmpty { arguments[key] = .string(value) }
        }
        return await reader.read(tool: String(toolName.dropFirst(prefix.count)), arguments: arguments)
    }

    static func draftDetail(_ draft: MailDraftPreview) -> String {
        draftDetail(draft, bodyLimit: 1_200, listing: listedAttachments)
    }

    static func draftDetail(_ draft: MailDraftPreview, bodyLimit: Int?, listing: Int) -> String {
        var lines: [String] = []
        if let to = draft.to { lines.append(L10n.format("To: %@", to)) }
        if let cc = draft.cc { lines.append(L10n.format("Cc: %@", cc)) }
        if let bcc = draft.bcc { lines.append(L10n.format("Bcc: %@", bcc)) }
        lines.append(L10n.format("Subject: %@", draft.subject ?? L10n.string("(no subject)")))
        if let saved = draft.saved {
            lines.append(L10n.format("Saved: %@", saved.formatted(date: .abbreviated, time: .shortened)))
        }
        lines += attachmentLines(draft.attachments, listing: listing)
        return detail(lines, draft.body, limit: bodyLimit)
    }

    private static func detail(_ lines: [String], _ body: String?, limit: Int?) -> String {
        var detail = lines.joined(separator: "\n")
        if let body = body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty {
            let preview = limit.map { body.count > $0 ? String(body.prefix($0)) + "…" : body } ?? body
            detail += (detail.isEmpty ? "" : "\n\n") + preview
        }
        return detail
    }

    static func attachmentLines(_ files: [GmailAttachmentFiles.File], listing: Int = listedAttachments) -> [String] {
        guard !files.isEmpty else { return [] }
        func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
        var lines = [L10n.format("Attachments: %@", size(files.compactMap(\.size).reduce(0, +)))]
        for file in files.prefix(listing) {
            lines.append("• " + (file.size.map { "\(file.name) (\(size($0)))" } ?? L10n.format("%@ (not found)", file.name)))
            if let place = file.place { lines.append("  " + place) }
        }
        if files.count > listing {
            lines.append(L10n.format("…and %lld more", Int64(files.count - listing)))
        }
        return lines
    }
}

struct MailDraftPreview: Equatable, Sendable {
    var to: String?
    var cc: String?
    var bcc: String?
    var subject: String?
    var saved: Date?
    var body: String?
    var attachments: [GmailAttachmentFiles.File] = []
}

extension MailDraftPreview {
    init(_ message: MailMessage) {
        func people(_ list: [MailAddress]) -> String? {
            list.isEmpty ? nil : list.map(MailComposition.formatted).joined(separator: ", ")
        }
        self.init(to: people(message.to), cc: people(message.cc), bcc: people(message.bcc),
                  subject: message.subject.isEmpty ? nil : message.subject,
                  saved: message.date == .distantPast ? nil : message.date, body: message.text,
                  attachments: message.attachments.map { GmailAttachmentFiles.File(name: $0.name, size: $0.size) })
    }
}

final class MailDraftReader: @unchecked Sendable {
    typealias Read = @Sendable (_ tool: String, _ arguments: [String: ToolJSON]) async -> MailDraftPreview?

    static let shared = MailDraftReader()

    private let lock = NSLock()
    private var reader: Read?
    private let timeout: Duration = .seconds(5)

    func set(_ read: Read?) {
        lock.withLock { reader = read }
    }

    func read(tool: String, arguments: [String: ToolJSON]) async -> MailDraftPreview? {
        guard let read = lock.withLock({ reader }) else { return nil }
        let timeout = timeout
        return await withTaskGroup(of: MailDraftPreview?.self) { group in
            group.addTask { await read(tool, arguments) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
