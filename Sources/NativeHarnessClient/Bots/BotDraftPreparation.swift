import Foundation

struct BotDraftPreparation: Sendable {
    let files: any BotDraftFileReading

    func prepared(_ content: BotDraftContent) async throws -> BotDraftContent {
        var content = content
        content.recipients = try addresses(content.recipients, kind: content.kind)
        content.cc = try addresses(content.cc, kind: content.kind)
        content.bcc = try addresses(content.bcc, kind: content.kind)
        if content.kind.needsRecipients, content.everyone.isEmpty { throw BotDraftRefusal.noRecipients }
        var attachments: [BotDraftAttachment] = []
        for file in content.attachments {
            attachments.append(try await read(file))
        }
        content.attachments = attachments
        if content.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, attachments.isEmpty {
            throw BotDraftRefusal.empty
        }
        return content
    }

    func attachmentsUnchanged(_ content: BotDraftContent) async -> Bool {
        for file in content.attachments {
            guard let current = try? await read(file), current == file else { return false }
        }
        return true
    }

    private func read(_ file: BotDraftAttachment) async throws -> BotDraftAttachment {
        let found: (size: Int, digest: String)
        do { found = try await files.read(file.location) } catch {
            throw BotDraftRefusal.attachmentUnreadable(file.location)
        }
        guard !found.digest.isEmpty else { throw BotDraftRefusal.attachmentUnreadable(file.location) }
        return BotDraftAttachment(location: file.location, name: file.name, size: found.size, digest: found.digest)
    }

    private func addresses(_ entries: [String], kind: BotDraftKind) throws -> [String] {
        let trimmed = entries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard kind == .mail || kind == .invite else { return trimmed }
        return try trimmed.flatMap { entry in
            let parsed = MailAddressList.parse(entry)
            guard !parsed.isEmpty, parsed.count == entry.filter({ $0 == "@" }).count else {
                throw BotDraftRefusal.badAddress(entry)
            }
            return parsed.map(MailComposition.formatted)
        }
    }
}
