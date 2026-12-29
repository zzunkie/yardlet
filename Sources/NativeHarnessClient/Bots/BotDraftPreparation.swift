import Crypto
import Foundation
import YardletRemote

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

    func reread(_ attachments: [BotDraftAttachment]) async throws -> [BotDraftAttachment] {
        var fresh: [BotDraftAttachment] = []
        for file in attachments { fresh.append(try await read(file)) }
        return fresh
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

struct BotDraftLocalFiles: BotDraftFileReading {
    func read(_ location: String) async throws -> (size: Int, digest: String) {
        let url = try Self.checked(location)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var size = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hash.update(data: chunk)
            size += chunk.count
        }
        return (size, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    static func checked(_ location: String) throws -> URL {
        guard PathRules.current.isAbsolute(location) else { throw BotDraftRefusal.attachmentUnreadable(location) }
        let components = URL(filePath: location).standardizedFileURL.pathComponents
        var prefix = URL(filePath: components.first ?? "/", directoryHint: .isDirectory)
        for (index, component) in components.enumerated().dropFirst() {
            prefix = prefix.appending(path: component)
            let link = (try? prefix.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
            guard !component.hasPrefix("."), !link || index == 1 else {
                throw BotDraftRefusal.attachmentUnreadable(location)
            }
        }
        guard let resolved = CanonicalPath.resolve(location),
              !URL(filePath: resolved).pathComponents.contains(where: { $0.hasPrefix(".") && $0 != "." }),
              (try? URL(filePath: resolved).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            throw BotDraftRefusal.attachmentUnreadable(location)
        }
        return URL(filePath: resolved)
    }
}
