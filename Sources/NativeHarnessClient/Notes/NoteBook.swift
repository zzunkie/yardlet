import Foundation
import Observation

@MainActor
@Observable
final class NoteBook {
    enum Status: Equatable { case idle, edited, saving, saved, failed(String) }
    enum Conflict: Equatable { case changed, missing }
    enum Asking: Equatable { case idle, asking(NSRange), failed(String) }

    struct Unresolved {
        let name: String
        let text: String
        var digest: String?
        let modified: Date
        var letters = NoteLetters()
        var attempted: String?
        var isConflicted = true
    }

    struct Edit: Equatable {
        let id = UUID()
        let range: NSRange
        let replacement: String
        let selection: NSRange
    }

    static let shownKey = "YardletNoteShown"

    private(set) var notes: [NoteSummary] = []
    private(set) var pinned: [String] = []
    private(set) var selection: String?
    private(set) var text = ""
    private(set) var status = Status.idle
    private(set) var conflict: Conflict?
    private(set) var loadID = UUID()
    private(set) var pendingEdit: Edit?
    private(set) var revision: NoteRevision?
    private(set) var asking = Asking.idle
    private(set) var hasListed = false
    private(set) var moved: NoteMove?
    var failure: String?

    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored var projectRoots: @MainActor () -> [URL]
    @ObservationIgnored var trash: @Sendable (URL) throws -> Void = { try Trash.move($0) }
    @ObservationIgnored var saveDelay: Duration = .milliseconds(700)
    @ObservationIgnored var watchInterval: Duration = .seconds(2)
    @ObservationIgnored private var digest: String?
    @ObservationIgnored private var isDirty = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var askTask: Task<Void, Never>?
    @ObservationIgnored var retryDelay: Duration = .seconds(2)
    @ObservationIgnored private let isOnWindows = PathRules.current.isWindows
    @ObservationIgnored private var letters = NoteLetters()
    @ObservationIgnored private var attempted: String?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var triedHeldAt = ContinuousClock.now
    @ObservationIgnored private var folderMark: NoteFolderMark?
    @ObservationIgnored private var unresolved: [NoteKey: Unresolved] = [:]
    @ObservationIgnored var commitEditing: (() -> Void)?

    init(defaults: UserDefaults, projectRoots: @escaping @MainActor () -> [URL] = { [] }) {
        self.defaults = defaults
        self.projectRoots = projectRoots
    }

    var library: NoteLibrary {
        NoteLibrary(folder: NoteFolder.resolve(in: defaults, projectRoots: projectRoots()), trash: trash)
    }

    var title: String { NoteTitle.shownTitle(of: text) }

    var ordered: (pinned: [NoteSummary], recent: [NoteSummary]) { NotePins.ordered(notes, pinned: pinned) }

    var hasUnsavedEdits: Bool { isDirty || !unresolved.isEmpty }

    var unsavedTitles: [String] {
        (isDirty ? [title] : []) + unresolved.values.sorted { $0.name < $1.name }.map { NoteTitle.shownTitle(of: $0.text) }
    }

    private var reserved: Set<String> { Set(unresolved.values.map(\.name)) }

    func url(of name: String) -> URL? { try? library.fileURL(name) }

    func refresh() {
        let library = library
        let mark = library.mark
        var listed = library.list()
        var held = unresolved.mapValues { (name: $0.name, text: $0.text, modified: $0.modified) }
        if let selection, isDirty, conflict != nil { held[NoteKey(selection)] = (selection, text, Date()) }
        let present = Set(listed.map { NoteKey($0.name) })
        for (key, kept) in held where !present.contains(key) {
            listed.append(NoteSummary(name: kept.name, title: NoteTitle.shownTitle(of: kept.text), excerpt: NoteTitle.excerpt(of: kept.text),
                                      modified: kept.modified, searchText: kept.text))
        }
        notes = listed.sorted { $0.modified == $1.modified ? $0.name < $1.name : $0.modified > $1.modified }
        pinned = NotePins.pinned(in: defaults)
        folderMark = mark
        hasListed = true
        followSpelling()
    }

    private func followSpelling() {
        guard isOnWindows, let name = selection,
              let shown = notes.first(where: { NoteKey($0.name) == NoteKey(name) })?.name, shown != name else { return }
        moved = NoteMove(from: name, to: shown)
        selection = shown
        defaults.set(shown, forKey: Self.shownKey)
    }

    func start() {
        let folder = library.folder
        let isReady = hasListed || DiskLook.isQuick(folder)
        if isReady { showLast() }
        watch(waking: isReady ? nil : folder)
    }

    private func showLast() {
        if !hasListed { refresh() }
        if selection == nil, let shown = defaults.string(forKey: Self.shownKey).map({ NoteKey($0) }),
           let note = notes.first(where: { NoteKey($0.name) == shown }) {
            open(note.name)
        }
    }

    func choose(_ folder: URL) {
        flush()
        guard !hasUnsavedEdits else {
            failure = L10n.string("Some notes have edits that aren't saved yet. Open them and save or close them first.")
            return
        }
        if let problem = NoteFolder.problem(choosing: folder, projectRoots: projectRoots()) {
            failure = problem.localizedDescription
            return
        }
        close()
        NoteFolder.remember(folder, in: defaults)
        refresh()
    }

    func stop() {
        flush()
        watchTask?.cancel()
        watchTask = nil
    }

    func create() {
        leave()
        do {
            let library = library
            let file = try library.create("", avoiding: reserved)
            NoteFolder.remember(library.folder, in: defaults)
            refresh()
            show(file)
        } catch {
            failure = error.localizedDescription
        }
    }

    func open(_ name: String) {
        guard selection.map({ NoteKey($0) }) != NoteKey(name) else { return }
        leave()
        if let kept = unresolved.removeValue(forKey: NoteKey(name)) {
            let look = library.look(at: name)
            selection = name
            text = kept.text
            digest = kept.digest
            letters = kept.letters
            forgetAttempts()
            attempted = kept.attempted
            isDirty = true
            conflict = switch look {
            case .missing: .missing
            case .unreadable: nil
            case let .digest(current): current == kept.digest || current == kept.attempted ? nil : .changed
            }
            status = .edited
            clearRevision()
            loadID = UUID()
            defaults.set(name, forKey: Self.shownKey)
            if conflict == nil { scheduleSave() }
            return
        }
        do {
            show(try library.read(name))
        } catch {
            failure = error.localizedDescription
            refresh()
        }
    }

    func close() {
        flush()
        if let selection { unresolved[NoteKey(selection)] = nil }
        if isOnWindows, conflict == nil { keepUnsaved() }
        selection = nil
        text = ""
        digest = nil
        letters = NoteLetters()
        forgetAttempts()
        isDirty = false
        conflict = nil
        clearRevision()
        status = .idle
        loadID = UUID()
        defaults.removeObject(forKey: Self.shownKey)
        refresh()
    }

    func putAway() {
        flush()
        guard conflict != nil, isDirty, let name = selection else { return close() }
        keepUnsaved()
        let kept = unresolved[NoteKey(name)]
        close()
        unresolved[NoteKey(name)] = kept
        refresh()
    }

    func dropUnsaved() {
        saveTask?.cancel()
        saveTask = nil
        unresolved = [:]
        forgetAttempts()
        let hadEdits = isDirty
        isDirty = false
        if hadEdits, let name = selection {
            if let file = try? library.read(name) { show(file) } else { close() }
        }
        refresh()
    }

    func follow(_ move: NoteMove) {
        let from = NoteKey(move.from), isShown = selection.map { NoteKey($0) } == from
        guard let name = move.to else {
            if isShown { putAway() }
            return
        }
        let to = NoteKey(name)
        guard to == from || unresolved[to] == nil else { return }
        commitTyping()
        if let kept = unresolved.removeValue(forKey: from) {
            unresolved[to] = Unresolved(name: name, text: kept.text, digest: kept.digest, modified: kept.modified,
                                        letters: kept.letters, attempted: kept.attempted, isConflicted: false)
        }
        guard isShown else { return }
        selection = name
        if conflict == .missing { conflict = nil }
        if isDirty, conflict == nil { scheduleSave() }
        check()
    }

    func rescue(skipping written: inout Set<String>) -> Int {
        saveTask?.cancel()
        let library = library, shown = selection.map { NoteKey($0) }
        var count = 0
        func keep(_ text: String, of name: String, _ letters: NoteLetters) -> NoteFile? {
            guard text.hasWords, !written.contains(text) else { return nil }
            let letters = letters.data(text) == nil ? NoteLetters() : letters
            let digest = letters.data(text).map(WorkspaceFileReplacement.digest)
            guard digest.map({ library.look(at: name) != .digest($0) }) ?? true,
                  let file = try? library.create(text, letters: letters) else { return nil }
            written.insert(text)
            count += 1
            return file
        }
        for (key, kept) in unresolved.sorted(by: { $0.value.name < $1.value.name }) where key != shown {
            if keep(kept.text, of: kept.name, kept.letters) != nil { unresolved[key] = nil }
        }
        if let name = selection, isDirty, let file = keep(text, of: name, letters) {
            unresolved[NoteKey(name)] = nil
            show(file)
        }
        if count > 0 { refresh() }
        return count
    }

    private func leave() {
        flush()
        guard conflict != nil || isOnWindows else { return }
        keepUnsaved()
    }

    private func keepUnsaved() {
        guard let name = selection, isDirty else { return }
        unresolved[NoteKey(name)] = Unresolved(name: name, text: text, digest: digest, modified: Date(), letters: letters,
                                               attempted: attempted, isConflicted: conflict != nil)
    }

    private func forgetAttempts() {
        attempted = nil
        failures = 0
    }

    private func show(_ file: NoteFile) {
        selection = file.name
        text = file.text
        digest = file.digest
        letters = file.letters
        forgetAttempts()
        isDirty = false
        conflict = nil
        status = .idle
        clearRevision()
        loadID = UUID()
        defaults.set(file.name, forKey: Self.shownKey)
    }

    func edit(_ typed: String) {
        let newText = isOnWindows ? NoteLetters.plain(typed).text : typed
        guard selection != nil, newText != text else { return }
        text = newText
        isDirty = true
        status = .edited
        if let revision, !revision.isCurrent(in: newText) { clearRevision() }
        scheduleSave()
    }

    func apply(_ range: NSRange, replacement: String, selecting: NSRange? = nil) {
        let length = (replacement as NSString).length
        pendingEdit = Edit(range: range, replacement: replacement,
                           selection: selecting ?? NSRange(location: range.location + length, length: 0))
    }

    func finish(_ edit: Edit) {
        if pendingEdit?.id == edit.id { pendingEdit = nil }
    }

    private func scheduleSave(after wait: Duration? = nil) {
        saveTask?.cancel()
        let delay = wait ?? saveDelay
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func commitTyping() {
        commitEditing?()
    }

    func flush() {
        commitTyping()
        saveTask?.cancel()
        saveTask = nil
        if isDirty { save() }
    }

    func save() {
        adoptAttempt()
        guard let name = selection, let digest, isDirty, conflict == nil else { return }
        status = .saving
        let library = library
        do {
            let saved = try library.save(name, text: text, expectedDigest: digest, letters: letters)
            self.digest = saved.digest
            forgetAttempts()
            isDirty = false
            status = .saved
            followTitle(of: name, in: library)
            refresh()
        } catch NoteLibraryError.changedOnDisk {
            conflict = .changed
            status = .edited
        } catch NoteLibraryError.missing {
            conflict = .missing
            status = .edited
            refresh()
        } catch {
            status = .failed(error.localizedDescription)
            tryAgain()
        }
    }

    private func tryAgain() {
        guard isOnWindows else { return }
        attempted = letters.data(text).map(WorkspaceFileReplacement.digest)
        failures += 1
        scheduleSave(after: min(retryDelay * (1 << min(failures - 1, 4)), .seconds(30)))
    }

    private func adoptAttempt() {
        guard let attempted, let name = selection, library.look(at: name) == .digest(attempted) else { return }
        digest = attempted
        self.attempted = nil
    }

    private func saveHeld() {
        guard isOnWindows, unresolved.values.contains(where: { !$0.isConflicted }),
              triedHeldAt.duration(to: .now) >= retryDelay * 5 else { return }
        triedHeldAt = .now
        let library = library
        for (key, kept) in unresolved where !kept.isConflicted {
            switch library.look(at: kept.name) {
            case .unreadable: continue
            case let .digest(current) where current == kept.digest || current == kept.attempted:
                unresolved[key]?.attempted = kept.letters.data(kept.text).map(WorkspaceFileReplacement.digest)
                if (try? library.save(kept.name, text: kept.text, expectedDigest: current, letters: kept.letters)) != nil {
                    unresolved[key] = nil
                }
            case .missing, .digest: unresolved[key]?.isConflicted = true
            }
        }
    }

    private func followTitle(of name: String, in library: NoteLibrary) {
        guard let next = try? library.rename(name, toTitle: NoteTitle.title(of: text), avoiding: reserved), next != name
        else { return }
        NotePins.rename(name, to: next, in: defaults)
        moved = NoteMove(from: name, to: next)
        selection = next
        defaults.set(next, forKey: Self.shownKey)
    }

    func keepMine() {
        commitTyping()
        saveTask?.cancel()
        guard let name = selection else { return }
        let library = library
        do {
            let saved = try library.replace(name, with: text, avoiding: reserved, letters: letters)
            unresolved[NoteKey(name)] = nil
            if saved.name != name {
                NotePins.rename(name, to: saved.name, in: defaults)
                moved = NoteMove(from: name, to: saved.name)
            }
            selection = saved.name
            digest = saved.digest
            forgetAttempts()
            isDirty = false
            conflict = nil
            status = .saved
            defaults.set(saved.name, forKey: Self.shownKey)
            followTitle(of: saved.name, in: library)
            refresh()
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func reloadFromDisk() {
        guard let name = selection else { return }
        do {
            show(try library.read(name))
            unresolved[NoteKey(name)] = nil
            refresh()
        } catch {
            guard isOnWindows, library.look(at: name) != .missing else { return conflict = .missing }
            if conflict == .changed { failure = error.localizedDescription }
            conflict = .changed
        }
    }

    func togglePin(_ name: String) {
        NotePins.toggle(name, in: defaults)
        pinned = NotePins.pinned(in: defaults)
    }

    func moveToTrash(_ name: String) {
        let key = NoteKey(name), isShown = selection.map { NoteKey($0) } == key, hadEdits = isShown && isDirty
        let isHeld = unresolved[key] != nil || (isShown && conflict == .missing)
        if isShown {
            saveTask?.cancel()
            isDirty = false
        }
        do {
            if !isHeld || library.look(at: name) != .missing { try library.moveToTrash(name) }
            unresolved[key] = nil
            NotePins.forget(name, in: defaults)
            moved = NoteMove(from: name, to: nil)
            if isShown { close() }
            refresh()
        } catch {
            guard isOnWindows else { return failure = error.localizedDescription }
            failure = L10n.format("Yardlet couldn't move the file to the Recycle Bin: %@", error.localizedDescription)
            guard hadEdits else { return }
            isDirty = true
            if conflict == nil { scheduleSave(after: retryDelay) }
        }
    }

    func insertImage(from source: URL, at range: NSRange) {
        do {
            let library = library
            let reference = try library.addImage(from: source)
            NoteFolder.remember(library.folder, in: defaults)
            let string = text as NSString
            let location = min(max(0, range.location), string.length)
            let range = NSRange(location: location, length: min(max(0, range.length), string.length - location))
            let before = range.location > 0 && string.character(at: range.location - 1) != 10 ? "\n" : ""
            apply(range, replacement: before + NoteMarkdown.imageReference(to: reference) + "\n")
        } catch {
            failure = error.localizedDescription
        }
    }

    func handoff(_ request: String) -> String {
        flush()
        var lines = [request.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let name = selection, let url = url(of: name) {
            lines.append(L10n.format("This is about my note “%@”, saved at %@.", title, url.nativePath))
        }
        let body = String(text.prefix(NoteRevisionPrompt.contextLimit * 2))
        if !body.isEmpty { lines.append("```markdown\n" + body + "\n```") }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    typealias Reviser = @MainActor (String, String, String) async throws -> (replacement: String, summary: String)

    func revise(_ range: NSRange, instruction: String, using reviser: @escaping Reviser) {
        let string = text as NSString
        guard range.length > 0, NSMaxRange(range) <= string.length else { return }
        guard range.length <= NoteRevisionPrompt.selectionLimit else {
            askTask?.cancel()
            revision = nil
            asking = .failed(L10n.string("This selection is too long to revise. Select a shorter passage."))
            return
        }
        askTask?.cancel()
        revision = nil
        asking = .asking(range)
        let snapshot = text
        let passage = string.substring(with: range)
        askTask = Task { [weak self] in
            do {
                let answer = try await reviser(passage, snapshot, instruction)
                guard let self, !Task.isCancelled else { return }
                let proposal = NoteRevision(range: range, replacement: self.fitting(answer.replacement), summary: answer.summary, in: snapshot)
                guard proposal.isCurrent(in: self.text) else {
                    self.asking = .failed(L10n.string("The text changed before the suggestion arrived."))
                    return
                }
                self.revision = proposal
                self.asking = .idle
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.asking = .failed(error.localizedDescription)
            }
        }
    }

    private func fitting(_ replacement: String) -> String {
        isOnWindows ? NoteLetters.plain(replacement).text : replacement
    }

    func acceptRevision() {
        commitTyping()
        guard let revision, revision.isCurrent(in: text) else { return clearRevision() }
        let length = (revision.replacement as NSString).length
        apply(revision.range, replacement: revision.replacement,
              selecting: NSRange(location: revision.range.location + length, length: 0))
        clearRevision()
    }

    func clearRevision() {
        askTask?.cancel()
        askTask = nil
        revision = nil
        asking = .idle
    }

    private func watch(waking folder: URL?) {
        guard watchTask == nil else { return }
        let interval = watchInterval
        watchTask = Task { [weak self] in
            if let folder {
                await Self.wake(folder)
                guard !Task.isCancelled else { return }
                self?.showLast()
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                if let folder = self?.library.folder { await Self.wake(folder) }
                guard !Task.isCancelled, let self else { return }
                self.check()
            }
        }
    }

    private static func wake(_ folder: URL) async {
        guard !DiskLook.isQuick(folder) else { return }
        _ = await DiskLook.wait(at: folder) { NoteFolder.itemType(at: folder) != nil }
    }

    func check() {
        adoptAttempt()
        saveHeld()
        let library = library
        var needsList = library.mark != folderMark
        if let name = selection, let digest, conflict == nil || (isOnWindows && conflict == .missing) {
            switch library.look(at: name) {
            case let .digest(current) where current == digest:
                if conflict != nil {
                    conflict = nil
                    needsList = true
                    if isDirty { scheduleSave() }
                }
            case .digest:
                if isDirty { conflict = .changed } else { reloadFromDisk() }
            case .missing:
                if conflict == nil { needsList = true }
                conflict = .missing
            case .unreadable: break
            }
        }
        if needsList { refresh() }
    }
}

struct NoteMove: Equatable {
    let id = UUID()
    let from: String
    let to: String?
}
