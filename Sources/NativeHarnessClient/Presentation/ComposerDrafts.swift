import Foundation
import Observation

@MainActor
@Observable
final class ComposerDrafts {
    let home = NewTaskDraft()
    let tasks = TaskComposerDraftStore()
    private(set) var storageFailure: StorageFailure?

    enum StorageFailure { case restore, save }

    @ObservationIgnored private let repository: any ComposerDraftRepository
    @ObservationIgnored private let saveDelay: Duration
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var loadFailed = false
    @ObservationIgnored private var isDirty = false
    @ObservationIgnored private var homeEdited = false
    @ObservationIgnored private var editedTasks = Set<UUID>()
    @ObservationIgnored private var retainedSessionIDs: Set<UUID>?

    init(repository: any ComposerDraftRepository = InMemoryComposerDraftRepository(),
         saveDelay: Duration = .milliseconds(250)) {
        self.repository = repository
        self.saveDelay = saveDelay
        restore()
        home.onChange = { [weak self] in
            guard let self else { return }
            self.homeEdited = true
            self.scheduleSave()
        }
        home.onPreparation = { [weak self] in self?.scheduleSave() }
        tasks.onChange = { [weak self] sessionID in
            guard let self else { return }
            self.editedTasks.insert(sessionID)
            self.scheduleSave()
        }
    }

    func retainSessions(_ sessionIDs: Set<UUID>) {
        retainedSessionIDs = sessionIDs
        tasks.retainSessions(sessionIDs)
    }

    func remove(for sessionID: UUID) {
        retainedSessionIDs?.remove(sessionID)
        tasks.remove(for: sessionID)
    }

    func retry() {
        if loadFailed { restore() }
        if !loadFailed { persistNow() }
    }

    func persistNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard !loadFailed, isDirty else { return }
        isDirty = false
        repository.save(ComposerDraftSnapshot(home: home.snapshot, tasks: tasks.snapshot)) { [weak self] saved in
            guard let self else { return }
            if !saved { isDirty = true }
            storageFailure = saved ? nil : .save
        }
    }

    private func restore() {
        do {
            let saved = try repository.load()
            if !homeEdited { home.apply(saved.home) }
            tasks.apply(saved.tasks, excluding: editedTasks)
            loadFailed = false
            storageFailure = nil
            if let retainedSessionIDs {
                tasks.retainSessions(retainedSessionIDs.union(editedTasks))
            }
        } catch {
            loadFailed = true
            storageFailure = .restore
        }
    }

    private func scheduleSave() {
        isDirty = true
        pendingSave?.cancel()
        guard !loadFailed else { return }
        let delay = saveDelay
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.persistNow()
        }
    }
}
