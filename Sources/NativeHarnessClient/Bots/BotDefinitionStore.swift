import Foundation

struct BotActiveDefinition: Equatable, Sendable {
    var revision: BotDefinitionRevision
    var document: BotDefinitionDocument

    var definition: BotDefinition { document.definition }
    var instructions: String { revision.snapshot.instructions }
}

struct BotPendingDefinition: Equatable, Sendable {
    var botID: String
    var createdAt: Date
    var snapshot: BotDefinitionSnapshot
    var change: BotDefinitionChange
    var rollbackOf: Int?
}

struct BotDefinitionStatus: Equatable, Sendable {
    enum Outcome: Equatable, Sendable { case unchanged, applied, pendingApproval, invalid, missing }

    var outcome: Outcome
    var active: BotActiveDefinition?
    var pending: BotPendingDefinition?
    var change: BotDefinitionChange?
    var diagnostics: [BotDefinitionDiagnostic] = []
}

enum BotDefinitionStoreError: Error, Equatable, Sendable {
    case invalidBotID(String)
    case invalid([BotDefinitionDiagnostic])
    case noPendingChange
    case changedSinceShown
    case unknownRevision(Int)
}

final class BotDefinitionStore: @unchecked Sendable {
    static let folderName = "bots"

    let root: URL
    let dataRoot: URL
    let state: BotStateStore
    let lock = NSLock()

    init(dataRoot: URL, state: BotStateStore) {
        self.dataRoot = dataRoot
        root = dataRoot.appending(path: Self.folderName, directoryHint: .isDirectory)
        self.state = state
    }

    func folder(for botID: String) throws -> URL {
        guard BotFolderNames.isPlainFileName(botID), BotFolderNames.sanitized(botID) == botID else {
            throw BotDefinitionStoreError.invalidBotID(botID)
        }
        return root.appending(path: botID, directoryHint: .isDirectory)
    }

    @discardableResult
    func create(_ document: BotDefinitionDocument, instructions: String, workspaceID: String,
                botID: String = UUID().uuidString) throws -> BotActiveDefinition {
        try lock.withLock {
            let snapshot = BotDefinitionSnapshot(definitionText: document.text, instructions: instructions)
            guard case .success = BotDefinitionDocument.parse(snapshot.definitionText) else {
                throw BotDefinitionStoreError.invalid([BotDefinitionDiagnostic(message: "The new definition does not read back")])
            }
            let folder = try folder(for: botID)
            try BotFiles.checkFolder(folder, in: root)
            try FileManager.default.createDirectory(at: folder.appending(path: BotDefinitionFiles.skills), withIntermediateDirectories: true)
            try write(snapshot, to: folder)
            try state.registerBot(botID, workspaceID: workspaceID)
            let revision = try state.applyRevision(snapshot, botID: botID, summary: "Created")
            return try active(from: revision)
        }
    }

    func active(botID: String) throws -> BotActiveDefinition? {
        try state.activeRevision(botID: botID).map(active(from:))
    }

    func revisions(botID: String) throws -> [BotDefinitionRevision] {
        try state.revisions(botID: botID)
    }

    func skills(botID: String) throws -> [String] {
        let folder = try folder(for: botID)
        try BotFiles.checkFolder(folder, in: root)
        let skills = folder.appending(path: BotDefinitionFiles.skills, directoryHint: .isDirectory)
        try BotFiles.checkFolder(skills, in: folder)
        return BotFiles.entries(in: skills).map(\.relativePath)
    }

    func lookImage(botID: String) throws -> URL? {
        guard case let .image(name)? = try active(botID: botID)?.definition.look else { return nil }
        let folder = try folder(for: botID)
        try BotFiles.checkFolder(folder, in: root)
        return BotFiles.regularFile(name, in: folder)
    }

    @discardableResult
    func refresh(botID: String) throws -> BotDefinitionStatus {
        try lock.withLock { try refreshLocked(botID: botID) }
    }

    @discardableResult
    func save(_ document: BotDefinitionDocument, instructions: String, botID: String) throws -> BotDefinitionStatus {
        try lock.withLock {
            try write(BotDefinitionSnapshot(definitionText: document.text, instructions: instructions), to: try folder(for: botID))
            return try refreshLocked(botID: botID)
        }
    }

    @discardableResult
    func approvePending(botID: String, contentHash: String) throws -> BotActiveDefinition {
        try lock.withLock {
            guard let pending = try state.pending(botID: botID) else { throw BotDefinitionStoreError.noPendingChange }
            guard pending.snapshot.contentHash == contentHash else { throw BotDefinitionStoreError.changedSinceShown }
            let folder = try folder(for: botID)
            if pending.rollbackOf == nil, (try? read(folder))??.contentHash != contentHash {
                throw BotDefinitionStoreError.changedSinceShown
            }
            let change = try changeLocked(botID: botID, to: pending.snapshot)
            let summary = pending.rollbackOf.map { "Rolled back to revision \($0)" } ?? change.summary
            let revision = try state.applyRevision(pending.snapshot, botID: botID, summary: summary + " (approved)")
            if pending.rollbackOf != nil { try write(pending.snapshot, to: folder) }
            return try active(from: revision)
        }
    }

    func rejectPending(botID: String) throws {
        try lock.withLock {
            guard let pending = try state.pending(botID: botID) else { throw BotDefinitionStoreError.noPendingChange }
            try state.clearPending(botID: botID)
            if pending.rollbackOf == nil, let active = try state.activeRevision(botID: botID) {
                try write(active.snapshot, to: try folder(for: botID))
            }
        }
    }

    @discardableResult
    func rollback(botID: String, to revisionID: Int) throws -> BotDefinitionStatus {
        try lock.withLock {
            guard let target = try state.revision(revisionID, botID: botID) else {
                throw BotDefinitionStoreError.unknownRevision(revisionID)
            }
            let change = try changeLocked(botID: botID, to: target.snapshot)
            if change.needsApproval {
                try state.stagePending(target.snapshot, botID: botID, rollbackOf: revisionID)
                return try statusLocked(.pendingApproval, botID: botID, change: change)
            }
            let revision = try state.applyRevision(target.snapshot, botID: botID, summary: "Rolled back to revision \(revisionID)")
            try write(revision.snapshot, to: try folder(for: botID))
            return BotDefinitionStatus(outcome: .applied, active: try active(from: revision), change: change)
        }
    }

    private func refreshLocked(botID: String) throws -> BotDefinitionStatus {
        let folder = try folder(for: botID)
        let snapshot: BotDefinitionSnapshot
        do {
            guard let read = try read(folder) else {
                let missing = BotDefinitionDiagnostic(message: "\(BotDefinitionFiles.definition) is missing")
                return try statusLocked(.missing, botID: botID, diagnostics: [missing])
            }
            snapshot = read
        } catch {
            let linked = BotDefinitionDiagnostic(message: "A bot file is a link or lies outside the bot folder, so it is not read")
            return try statusLocked(.invalid, botID: botID, diagnostics: [linked])
        }
        let activeRevision = try state.activeRevision(botID: botID)
        if activeRevision?.snapshot.contentHash == snapshot.contentHash {
            if let pending = try state.pending(botID: botID), pending.rollbackOf == nil { try state.clearPending(botID: botID) }
            return try statusLocked(.unchanged, botID: botID)
        }
        var candidate: BotDefinitionDocument
        switch BotDefinitionDocument.parse(snapshot.definitionText) {
        case let .failure(failure):
            return try statusLocked(.invalid, botID: botID, diagnostics: failure.diagnostics)
        case let .success(document):
            candidate = document
        }
        if case let .image(name) = candidate.definition.look, BotFiles.regularFile(name, in: folder) == nil {
            candidate.warnings.append(BotDefinitionDiagnostic(
                line: candidate.root.entry("look")?.line,
                message: "“\(name)” is missing, a link or outside the bot folder; the standard look is shown",
                severity: .warning))
        }
        let change = try changeLocked(botID: botID, to: snapshot, candidate: candidate)
        if change.needsApproval || activeRevision == nil {
            if try state.workspaceID(of: botID) == nil { return BotDefinitionStatus(outcome: .pendingApproval, change: change) }
            try state.stagePending(snapshot, botID: botID)
            return try statusLocked(.pendingApproval, botID: botID, change: change, diagnostics: candidate.warnings)
        }
        let revision = try state.applyRevision(snapshot, botID: botID, summary: change.isEmpty ? "Edited" : change.summary)
        return BotDefinitionStatus(outcome: .applied, active: try active(from: revision), change: change,
                                   diagnostics: candidate.warnings)
    }

    private func changeLocked(botID: String, to snapshot: BotDefinitionSnapshot,
                              candidate: BotDefinitionDocument? = nil) throws -> BotDefinitionChange {
        let candidate = try candidate ?? BotDefinitionDocument.parse(snapshot.definitionText).get()
        let current = try state.activeRevision(botID: botID)
        let currentDocument = current.flatMap { try? BotDefinitionDocument.parse($0.snapshot.definitionText).get() }
        return BotDefinitionChangeClassifier.classify(from: currentDocument, instructions: current?.snapshot.instructions,
                                                      to: candidate, instructions: snapshot.instructions)
    }

    private func statusLocked(_ outcome: BotDefinitionStatus.Outcome, botID: String, change: BotDefinitionChange? = nil,
                              diagnostics: [BotDefinitionDiagnostic] = []) throws -> BotDefinitionStatus {
        let active = try state.activeRevision(botID: botID).map(active(from:))
        let pending = try state.pending(botID: botID).map { stored in
            BotPendingDefinition(botID: botID, createdAt: stored.createdAt, snapshot: stored.snapshot,
                                 change: (try? changeLocked(botID: botID, to: stored.snapshot)) ?? change
                                    ?? BotDefinitionChange(changedFields: [], widenings: []),
                                 rollbackOf: stored.rollbackOf)
        }
        return BotDefinitionStatus(outcome: outcome, active: active, pending: pending, change: change, diagnostics: diagnostics)
    }

    private func active(from revision: BotDefinitionRevision) throws -> BotActiveDefinition {
        let document = try BotDefinitionDocument.parse(revision.snapshot.definitionText).get()
        return BotActiveDefinition(revision: revision, document: document)
    }

    private func read(_ folder: URL) throws -> BotDefinitionSnapshot? {
        try BotFiles.checkFolder(folder, in: root)
        guard let definition = try BotFiles.readText(BotDefinitionFiles.definition, in: folder) else { return nil }
        let instructions = try BotFiles.readText(BotDefinitionFiles.instructions, in: folder) ?? ""
        return BotDefinitionSnapshot(definitionText: definition, instructions: instructions)
    }

    private func write(_ snapshot: BotDefinitionSnapshot, to folder: URL) throws {
        try BotFiles.write(snapshot.definitionText, named: BotDefinitionFiles.definition, in: folder, root: root)
        try BotFiles.write(snapshot.instructions, named: BotDefinitionFiles.instructions, in: folder, root: root)
    }
}

extension BotDefinitionStore {
    @discardableResult
    func turnOnSendByWord(botID: String) throws -> BotActiveDefinition {
        try lock.withLock {
            guard let revision = try state.activeRevision(botID: botID) else { throw BotDefinitionStoreError.noPendingChange }
            let current = try active(from: revision)
            guard try state.pending(botID: botID) == nil,
                  try read(try folder(for: botID))?.contentHash == revision.snapshot.contentHash else {
                throw BotDefinitionStoreError.changedSinceShown
            }
            guard !current.definition.sendByWord else { return current }
            var document = current.document
            document.update { $0.sendByWord = true }
            let snapshot = BotDefinitionSnapshot(definitionText: document.text, instructions: current.instructions)
            try write(snapshot, to: try folder(for: botID))
            let change = try changeLocked(botID: botID, to: snapshot)
            return try active(from: try state.applyRevision(snapshot, botID: botID, summary: change.summary + " (approved)"))
        }
    }
}
