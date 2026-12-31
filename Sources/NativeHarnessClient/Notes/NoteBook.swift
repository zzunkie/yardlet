import Foundation
import Observation

@MainActor
@Observable
final class NoteBook {
    enum Status: Equatable { case idle, edited, saving, saved, failed(String) }
    enum Conflict: Equatable { case changed, missing }
    enum Asking: Equatable { case idle, asking(NSRange), failed(String) }

    struct Unresolved {
        let text: String
        let digest: String?
        let modified: Date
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
    @ObservationIgnored private var folderDate: Date?
    @ObservationIgnored private var unresolved: [String: Unresolved] = [:]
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

    func url(of name: String) -> URL? { try? library.fileURL(name) }

    func refresh() {
        let library = library
        var listed = library.list()
        var held = unresolved.mapValues { (text: $0.text, modified: $0.modified) }
        if let selection, isDirty, conflict != nil { held[selection] = (text, Date()) }
        let present = Set(listed.map(\.name))
        for (name, kept) in held where !present.contains(name) {
            listed.append(NoteSummary(name: name, title: NoteTitle.shownTitle(of: kept.text), excerpt: NoteTitle.excerpt(of: kept.text),
                                      modified: kept.modified, searchText: kept.text))
        }
        notes = listed.sorted { $0.modified == $1.modified ? $0.name < $1.name : $0.modified > $1.modified }
        pinned = NotePins.pinned(in: defaults)
        folderDate = Self.date(of: library.folder)
        hasListed = true
    }

    func start() {
        if !hasListed { refresh() }
        if selection == nil, let shown = defaults.string(forKey: Self.shownKey), notes.contains(where: { $0.name == shown }) {
            open(shown)
        }
        watch()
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
            let file = try library.create("", avoiding: Set(unresolved.keys))
            NoteFolder.remember(library.folder, in: defaults)
            refresh()
            show(file)
        } catch {
            failure = error.localizedDescription
        }
    }

    func open(_ name: String) {
        guard name != selection else { return }
        leave()
        if let kept = unresolved.removeValue(forKey: name) {
            let current = library.digest(of: name)
            selection = name
            text = kept.text
            digest = kept.digest
            isDirty = true
            conflict = current == nil ? .missing : current == kept.digest ? nil : .changed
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
        if let selection { unresolved[selection] = nil }
        selection = nil
        text = ""
        digest = nil
        isDirty = false
        conflict = nil
        clearRevision()
        status = .idle
        loadID = UUID()
        defaults.removeObject(forKey: Self.shownKey)
        refresh()
    }

    private func leave() {
        flush()
        guard let name = selection, conflict != nil, isDirty else { return }
        unresolved[name] = Unresolved(text: text, digest: digest, modified: Date())
    }

    private func show(_ file: NoteFile) {
        selection = file.name
        text = file.text
        digest = file.digest
        isDirty = false
        conflict = nil
        status = .idle
        clearRevision()
        loadID = UUID()
        defaults.set(file.name, forKey: Self.shownKey)
    }

    func edit(_ newText: String) {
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

    private func scheduleSave() {
        saveTask?.cancel()
        let delay = saveDelay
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
        guard let name = selection, let digest, isDirty, conflict == nil else { return }
        status = .saving
        let library = library
        do {
            let saved = try library.save(name, text: text, expectedDigest: digest)
            self.digest = saved.digest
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
        }
    }

    private func followTitle(of name: String, in library: NoteLibrary) {
        guard let next = try? library.rename(name, toTitle: NoteTitle.title(of: text), avoiding: Set(unresolved.keys)), next != name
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
            let saved = try library.replace(name, with: text, avoiding: Set(unresolved.keys))
            unresolved[name] = nil
            if saved.name != name {
                NotePins.rename(name, to: saved.name, in: defaults)
                moved = NoteMove(from: name, to: saved.name)
            }
            selection = saved.name
            digest = saved.digest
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
            unresolved[name] = nil
            refresh()
        } catch {
            conflict = .missing
        }
    }

    func togglePin(_ name: String) {
        NotePins.toggle(name, in: defaults)
        pinned = NotePins.pinned(in: defaults)
    }

    func moveToTrash(_ name: String) {
        let isShown = name == selection
        let isHeld = unresolved[name] != nil || (isShown && conflict == .missing)
        if isShown {
            saveTask?.cancel()
            isDirty = false
        }
        do {
            if !isHeld || library.digest(of: name) != nil { try library.moveToTrash(name) }
            unresolved[name] = nil
            NotePins.forget(name, in: defaults)
            moved = NoteMove(from: name, to: nil)
            if isShown { close() }
            refresh()
        } catch {
            failure = error.localizedDescription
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
            lines.append(L10n.format("This is about my note “%@”, saved at %@.", title, url.path(percentEncoded: false)))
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
                let proposal = NoteRevision(range: range, replacement: answer.replacement, summary: answer.summary, in: snapshot)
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

    private func watch() {
        guard watchTask == nil else { return }
        let interval = watchInterval
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                self.check()
            }
        }
    }

    func check() {
        let library = library
        var needsList = Self.date(of: library.folder) != folderDate
        if let name = selection, let digest, conflict == nil {
            if let current = library.digest(of: name) {
                if current != digest {
                    if isDirty { conflict = .changed } else { reloadFromDisk() }
                }
            } else {
                conflict = .missing
                needsList = true
            }
        }
        if needsList { refresh() }
    }

    private static func date(of folder: URL) -> Date? {
        guard NoteFolder.itemType(at: folder) == .typeDirectory else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: folder.path(percentEncoded: false)))?[.modificationDate] as? Date
    }
}

struct NoteMove: Equatable {
    let id = UUID()
    let from: String
    let to: String?
}
