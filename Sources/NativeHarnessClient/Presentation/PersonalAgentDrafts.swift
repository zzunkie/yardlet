import Crypto
import Foundation
import Observation
import YardletRemote

struct PersonalAgentDraftFile: Identifiable, Equatable {
    enum State: Equatable {
        case queued, uploading
        case uploaded(PersonalAgentUploadedFile)
        case failed(PersonalAgentFailure)
    }
    let id: UUID
    let name: String
    let mimeType: String
    let sizeBytes: Int
    let copy: URL
    var state: State

    var shownName: String { uploaded?.name ?? name }
    var uploaded: PersonalAgentUploadedFile? { if case let .uploaded(file) = state { file } else { nil } }
    var isInProgress: Bool { state == .queued || state == .uploading }
    var failure: PersonalAgentFailure? { if case let .failed(value) = state { value } else { nil } }
    var isImage: Bool { mimeType.hasPrefix("image/") }
}

struct PersonalAgentFileSource: Sendable {
    let url: URL
    var declaredType: String?
}

@MainActor @Observable
final class PersonalAgentDraft {
    let editor = TaskComposerDraft()
    private(set) var pending: PersonalAgentSubmission?
    private(set) var storageFailed = false
    private(set) var files: [PersonalAgentDraftFile] = []
    var isSending = false
    private(set) var isAddingFiles = false
    var waitsForUploads = false
    var failure: PersonalAgentFailure?
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var unreadable = false
    @ObservationIgnored private var settled: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var discarded: [URL] = []
    @ObservationIgnored private var holdsSaves = false
    @ObservationIgnored private lazy var filesDirectory: URL = file.map {
        URL(filePath: $0.deletingPathExtension().path(percentEncoded: false) + "-files", directoryHint: .isDirectory)
    } ?? FileManager.default.temporaryDirectory.appending(path: "Yardlet Dot Files", directoryHint: .isDirectory)
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    var needsRecovery: Bool { unreadable }

    private struct Record: Codable {
        var version = 1
        let text: String
        let pending: PersonalAgentSubmission?
        var files: [SavedFile]?
    }

    private struct SavedFile: Codable {
        let id: UUID
        let name: String
        let mimeType: String
        let sizeBytes: Int
        let copyName: String
        let uploaded: PersonalAgentUploadedFile?
    }

    init(file: URL? = nil) {
        self.file = file
        if let file {
            var readable = true
            do {
                let record = try StateFile.data(file).map { try JSONDecoder().decode(Record.self, from: $0) }
                    ?? Record(text: "", pending: nil)
                guard (1...3).contains(record.version) else { throw CocoaError(.coderReadCorrupt) }
                editor.text = record.text
                pending = record.pending
                files = (record.files ?? []).map { saved in
                    let copyName = Self.isCopyName(saved.copyName) ? saved.copyName : "file"
                    return .init(id: saved.id, name: saved.name, mimeType: saved.mimeType, sizeBytes: saved.sizeBytes,
                          copy: filesDirectory.appending(path: saved.id.uuidString).appending(path: copyName),
                          state: saved.uploaded.map { .uploaded($0) } ?? .failed(.uploadInterrupted))
                }
                if let pending {
                    failure = .deliveryUnknown
                    editor.startSending(pending.text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            } catch { unreadable = true; storageFailed = true; readable = false }
            if readable { reconcileCopies() }
        }
        editor.onChange = { [weak self] in
            guard let self, !self.holdsSaves else { return }
            _ = self.save()
        }
    }

    var hasUploadsInProgress: Bool { isAddingFiles || files.contains(where: \.isInProgress) }
    var hasFailedUploads: Bool { files.contains { $0.failure != nil } }

    func file(_ id: UUID) -> PersonalAgentDraftFile? { files.first { $0.id == id } }

    func addFiles(_ sources: [PersonalAgentFileSource]) async -> [UUID] {
        await add(sources.map { .file($0) })
    }

    func addImage(name: String, mimeType: String, encode: @escaping @Sendable () -> Data?) async -> [UUID] {
        await add([.data(encode, name: name, mimeType: mimeType)])
    }

    private enum Incoming: Sendable {
        case file(PersonalAgentFileSource)
        case data(@Sendable () -> Data?, name: String, mimeType: String)
    }

    private func add(_ incoming: [Incoming]) async -> [UUID] {
        guard pending == nil, !isSending, !isAddingFiles, !unreadable else { return [] }
        let room = PersonalAgentFileRules.maximumCount - files.count
        var refused = incoming.count > room
        let directory = filesDirectory
        isAddingFiles = true
        let copies = await Task.detached(priority: .userInitiated) {
            incoming.prefix(max(0, room)).map { Self.copy($0, into: directory) }
        }.value
        isAddingFiles = false
        defer { resumeIfSettled() }
        var added: [UUID] = []
        for copy in copies {
            guard let copy else { refused = true; continue }
            guard pending == nil, !isSending, !unreadable, files.count < PersonalAgentFileRules.maximumCount else {
                try? FileManager.default.removeItem(at: copy.copy.deletingLastPathComponent())
                refused = true
                continue
            }
            files.append(copy)
            added.append(copy.id)
        }
        if refused {
            editor.refuseAttachment(PersonalAgentFailure.attachmentLimit.message)
        } else if !added.isEmpty {
            editor.dropAttachmentNotice()
        }
        if !added.isEmpty, !save() {
            for id in added { if let index = files.firstIndex(where: { $0.id == id }) { files[index].state = .failed(.draftStorage) } }
            return []
        }
        return added
    }

    nonisolated private static func copy(_ incoming: Incoming, into directory: URL) -> PersonalAgentDraftFile? {
        let manager = FileManager.default
        let id = UUID()
        let name: String, declared: String?
        var bytes = Data()
        switch incoming {
        case let .file(source):
            let values = try? source.url.fileValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true, let size = values?.fileSize, PersonalAgentFileRules.accepts(size: size)
            else { return nil }
            name = PersonalAgentFileRules.displayName(source.url.lastPathComponent)
            declared = source.declaredType
        case let .data(encode, value, type):
            guard let data = encode(), PersonalAgentFileRules.accepts(size: data.count) else { return nil }
            name = PersonalAgentFileRules.displayName(value)
            declared = type
            bytes = data
        }
        let ext = (name as NSString).pathExtension.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(12)
        let copyName = ext.isEmpty ? "file" : "file." + ext
        let folder = directory.appending(path: id.uuidString, directoryHint: .isDirectory)
        let target = folder.appending(path: copyName)
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path(percentEncoded: false))
            switch incoming {
            case let .file(source):
                try manager.copyItem(at: source.url, to: target)
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path(percentEncoded: false))
            case .data: try StateFile.write(bytes, to: target, isPrivate: true)
            }
            guard let size = try target.fileValues(forKeys: [.fileSizeKey]).fileSize,
                  PersonalAgentFileRules.accepts(size: size) else { throw CocoaError(.fileReadTooLarge) }
            let mimeType = PersonalAgentFileRules.mimeType(name: name, declared: declared)
            let note = folder.appending(path: noteName)
            try StateFile.write(JSONEncoder().encode(SavedFile(id: id, name: name, mimeType: mimeType, sizeBytes: size,
                                                               copyName: copyName, uploaded: nil)),
                                to: note, isPrivate: true)
            return .init(id: id, name: name, mimeType: mimeType, sizeBytes: size, copy: target, state: .queued)
        } catch {
            try? manager.removeItem(at: folder)
            return nil
        }
    }

    nonisolated private static let noteName = "about.json"
    nonisolated private static let discardedSuffix = ".discarded"

    nonisolated static func isCopyName(_ name: String) -> Bool {
        guard name.hasPrefix("file") else { return false }
        let rest = name.dropFirst(4)
        guard let dot = rest.first else { return true }
        let ext = rest.dropFirst()
        return dot == "." && (1...12).contains(ext.count) && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    func setState(_ id: UUID, _ state: PersonalAgentDraftFile.State) {
        guard let index = files.firstIndex(where: { $0.id == id }), files[index].state != state else { return }
        files[index].state = state
        if case .uploaded = state, !save() { files[index].state = .failed(.draftStorage) }
        resumeIfSettled()
    }

    func removeFile(_ id: UUID) {
        guard pending == nil, !isSending, let file = file(id) else { return }
        drop([file])
        resumeIfSettled()
    }

    private func drop(_ gone: [PersonalAgentDraftFile]) {
        guard !gone.isEmpty else { return }
        let manager = FileManager.default
        var dropped = Set<UUID>()
        for file in gone {
            let folder = file.copy.deletingLastPathComponent()
            let aside = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + Self.discardedSuffix)
            if (try? manager.moveItem(at: folder, to: aside)) != nil {
                discarded.append(aside)
            } else if !manager.fileExists(atPath: folder.path(percentEncoded: false))
                        || (try? manager.removeItem(at: folder.appending(path: Self.noteName))) != nil {
                discarded.append(folder)
            } else { continue }
            dropped.insert(file.id)
        }
        files.removeAll { dropped.contains($0.id) }
        _ = save()
    }

    func uploadsSettled() async {
        guard hasUploadsInProgress else { return }
        await withCheckedContinuation { settled.append($0) }
        if hasUploadsInProgress { await uploadsSettled() }
    }

    private func resumeIfSettled() {
        guard !hasUploadsInProgress, !settled.isEmpty else { return }
        let waiting = settled
        settled = []
        waiting.forEach { $0.resume() }
    }

    private func reconcileCopies() {
        let manager = FileManager.default
        let listed = Set(files.map(\.id))
        let entries = (try? manager.contentsOfDirectory(at: filesDirectory, includingPropertiesForKeys: nil)) ?? []
        var restored = false
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = entry.lastPathComponent
            if name.hasSuffix(Self.discardedSuffix), let id = UUID(uuidString: String(name.dropLast(Self.discardedSuffix.count))) {
                if listed.contains(id) {
                    try? manager.moveItem(at: entry, to: filesDirectory.appending(path: id.uuidString, directoryHint: .isDirectory))
                } else {
                    try? manager.removeItem(at: entry)
                }
                continue
            }
            guard let id = UUID(uuidString: name), !listed.contains(id), files.count < PersonalAgentFileRules.maximumCount,
                  let note = try? JSONDecoder().decode(SavedFile.self, from: Data(contentsOf: entry.appending(path: Self.noteName))),
                  note.id == id, Self.isCopyName(note.copyName),
                  manager.fileExists(atPath: entry.appending(path: note.copyName).path(percentEncoded: false)) else { continue }
            files.append(.init(id: id, name: note.name, mimeType: note.mimeType, sizeBytes: note.sizeBytes,
                               copy: entry.appending(path: note.copyName), state: .failed(.uploadInterrupted)))
            restored = true
        }
        if restored { _ = save() }
    }

    func prepare(_ intended: Intended? = nil) -> PersonalAgentSubmission? {
        guard !isSending, !unreadable else { return nil }
        let wasPending = pending != nil
        if pending == nil {
            let intended = intended ?? self.intended
            let chosen = intended.files.map { id in files.first { $0.id == id }?.uploaded }
            guard !chosen.contains(where: { $0 == nil }) else { return nil }
            var submission = PersonalAgentSubmission(text: intended.text, attachments: chosen.compactMap { $0 })
            submission.replyTarget = intended.reply
            guard !submission.isEmpty else { return nil }
            pending = submission
        }
        guard save() else {
            if !wasPending { pending = nil }
            return nil
        }
        return pending
    }

    struct Intended: Equatable {
        let text: String
        let files: [UUID]
        var reply: PersonalAgentReplyTarget? = nil
    }

    var intended: Intended { intended(replyingTo: nil) }

    func intended(replyingTo reply: PersonalAgentReplyTarget?, saying words: String? = nil) -> Intended {
        .init(text: words ?? editor.text, files: files.map(\.id), reply: reply)
    }

    func accepted(_ requestID: String) {
        guard let submission = pending, submission.requestID == requestID else { return }
        pending = nil
        failure = nil
        holdsSaves = true
        let unsent = editor.unsentText()
        editor.text = editor.text == submission.text ? "" : unsent
        editor.notice = nil
        holdsSaves = false
        let sent = Set(submission.attachments.map(\.fileID))
        let gone = files.filter { $0.uploaded.map { sent.contains($0.fileID) } == true }
        if gone.isEmpty { _ = save() } else { drop(gone) }
    }

    func failed(_ failure: PersonalAgentFailure, retry: Bool) {
        self.failure = failure
        if !retry, failure == .sendRejected || failure == .verificationRequired || failure == .attachmentsNotAllowed
            || failure == .repliesNotAllowed {
            pending = nil
        }
        _ = save()
    }

    @discardableResult
    func resumeEditing() -> Bool {
        guard !isSending, !unreadable else { return false }
        let previous = pending
        pending = nil
        guard save() else { pending = previous; return false }
        failure = nil
        return true
    }

    @discardableResult
    func recoverStorage() -> Bool {
        guard !isSending, unreadable, let file else { return false }
        do {
            let backup = file.appendingPathExtension("backup-" + UUID().uuidString)
            try FileManager.default.copyItem(at: file, to: backup)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
            unreadable = false
            guard save() else { unreadable = true; return false }
            failure = nil
            return true
        } catch { storageFailed = true; return false }
    }

    @discardableResult
    func save() -> Bool {
        guard !unreadable else { storageFailed = true; return false }
        guard let file else {
            discarded.forEach { try? FileManager.default.removeItem(at: $0) }
            discarded = []
            storageFailed = false
            return true
        }
        do {
            let manager = FileManager.default
            let directory = file.deletingLastPathComponent()
            try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let saved = files.map { file in
                SavedFile(id: file.id, name: file.name, mimeType: file.mimeType, sizeBytes: file.sizeBytes,
                          copyName: file.copy.lastPathComponent, uploaded: file.uploaded)
            }
            let attached = !saved.isEmpty || pending?.attachments.isEmpty == false
            let version = pending?.replyTarget != nil ? 3 : attached ? 2 : 1
            let record = Record(version: version, text: editor.text, pending: pending, files: attached ? saved : nil)
            try StateFile.write(JSONEncoder().encode(record), to: file, isPrivate: true)
            storageFailed = false
            let kept = Set(files.map { $0.copy.deletingLastPathComponent().lastPathComponent })
            for folder in discarded where !kept.contains(folder.lastPathComponent) { try? manager.removeItem(at: folder) }
            discarded = []
            return true
        } catch { storageFailed = true; return false }
    }
}

@MainActor
final class PersonalAgentDrafts {
    private let fileURL: ([String]) -> URL?
    private var values: [String: PersonalAgentDraft] = [:]
    private var optionReplies: [String: PersonalAgentOptionReply] = [:]

    init(fileURL: @escaping ([String]) -> URL? = { _ in nil }) { self.fileURL = fileURL }

    convenience init(directory: URL) {
        self.init { binding in
            let key = SHA256.hash(data: try! JSONEncoder().encode(binding)).map { String(format: "%02x", $0) }.joined()
            return directory.appending(path: key + ".json")
        }
    }

    func draft(source: String, identity: PersonalAgentIdentity) -> PersonalAgentDraft {
        let binding = [identity.provider.scoped(source), identity.accountID, identity.userID, identity.agentID, identity.roomID]
        let key = String(decoding: try! JSONEncoder().encode(binding), as: UTF8.self)
        if let draft = values[key] { return draft }
        let draft = PersonalAgentDraft(file: fileURL(binding))
        values[key] = draft
        return draft
    }

    func optionReply(source: String, identity: PersonalAgentIdentity) -> PersonalAgentOptionReply {
        let binding = [identity.provider.scoped(source), identity.accountID, identity.userID, identity.agentID, identity.roomID]
        let key = String(decoding: try! JSONEncoder().encode(binding), as: UTF8.self)
        if let reply = optionReplies[key] { return reply }
        let file = fileURL(binding).map { $0.deletingPathExtension().appendingPathExtension("option-reply.json") }
        let reply = PersonalAgentOptionReply(file: file)
        optionReplies[key] = reply
        return reply
    }

    #if DEBUG
    var opened: [PersonalAgentDraft] { Array(values.values) }
    #endif
}
