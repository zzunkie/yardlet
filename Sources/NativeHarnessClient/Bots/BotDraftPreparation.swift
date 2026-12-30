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
        let titled = content.kind == .invite && !content.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if content.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, attachments.isEmpty, !titled {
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
        let rules = PathRules.current
        guard let chain = ancestry(location, rules: rules) else { throw BotDraftRefusal.attachmentUnreadable(location) }
        for (index, item) in chain.enumerated() {
            let url = URL(filePath: rules.nativePath(item))
            let systemLink = !rules.isWindows && index == 0 && index < chain.count - 1
            guard BotFiles.exists(url), systemLink || !BotFiles.isLink(url) else {
                throw BotDraftRefusal.attachmentUnreadable(location)
            }
        }
        guard let resolved = CanonicalPath.resolve(location),
              !rules.names(resolved).contains(where: { $0.hasPrefix(".") }),
              (try? URL(filePath: resolved).resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            throw BotDraftRefusal.attachmentUnreadable(location)
        }
        return URL(filePath: resolved)
    }

    static func ancestry(_ location: String, rules: PathRules) -> [String]? {
        guard rules.isAbsolute(location) else { return nil }
        let names = rules.names(location)
        guard !names.contains(where: { $0.hasPrefix(".") }) else { return nil }
        if rules.isWindows {
            let drive = { (name: String) in name.count == 2 && name.first?.isLetter == true && name.last == ":" }
            guard !names.contains(where: { PathRules.isReadAsAnotherNameOnWindows($0) || ($0.contains(":") && !drive($0)) })
            else { return nil }
        }
        var chain: [String] = []
        var step = location
        while let parent = rules.parent(of: step) {
            chain.insert(step, at: 0)
            step = parent
        }
        return chain.isEmpty ? nil : chain
    }
}
