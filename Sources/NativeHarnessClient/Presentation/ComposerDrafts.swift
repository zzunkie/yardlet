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
    @ObservationIgnored private let restoreDelays: [Duration]
    @ObservationIgnored private var pendingRestore: Task<Void, Never>?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var loadFailed = false
    @ObservationIgnored private var isDirty = false
    @ObservationIgnored private var homeEdited = false
    @ObservationIgnored private var editedTasks = Set<UUID>()
    @ObservationIgnored private var retainedSessionIDs: Set<UUID>?

    init(repository: any ComposerDraftRepository = InMemoryComposerDraftRepository(),
         saveDelay: Duration = .milliseconds(250),
         restoreDelays: [Duration] = [5, 10, 20, 40, 80, 160].map { .seconds($0) }) {
        self.repository = repository
        self.restoreDelays = restoreDelays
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
        if loadFailed, isDirty { restore() }
        guard !loadFailed, isDirty else { return }
        isDirty = false
        let held = tasks.heldSwitches
        repository.save(ComposerDraftSnapshot(home: home.snapshot, tasks: tasks.snapshot,
                                              heldSwitches: held.isEmpty ? nil : held)) { [weak self] saved in
            guard let self else { return }
            if !saved { isDirty = true }
            storageFailure = saved ? nil : .save
        }
    }

    private func restore() {
        do {
            let saved = try repository.load()
            if !homeEdited { home.apply(saved.home) }
            tasks.apply(saved.tasks, holding: saved.heldSwitches ?? [:], excluding: editedTasks)
            loadFailed = false
            storageFailure = nil
            if let retainedSessionIDs {
                tasks.retainSessions(retainedSessionIDs.union(editedTasks))
            }
        } catch {
            loadFailed = true
            storageFailure = .restore
            restoreLater()
        }
    }

    private func restoreLater() {
        guard pendingRestore == nil else { return }
        let delays = restoreDelays
        pendingRestore = Task { @MainActor [weak self] in
            for delay in delays {
                try? await Task.sleep(for: delay)
                guard let self, self.loadFailed else { break }
                self.retry()
            }
            self?.pendingRestore = nil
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
