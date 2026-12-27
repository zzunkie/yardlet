import Foundation
import UWP
import WinUI
import YardletRemote

struct UnsavedReviewComments {
    struct Place: Hashable {
        let scope: GitDiffScope
        let commit: String?
        let repository: String?
        let section: DiffFileSection

        init(_ review: DiffReviewPreferences, section: DiffFileSection) {
            scope = review.scope
            commit = review.scope == .commit ? review.commit : nil
            repository = review.scope == .lastTurn ? nil : review.repositoryPath
            self.section = section
        }

        func isMissing(from snapshot: DiffSnapshot, of review: DiffReviewPreferences) -> Bool {
            scope != .lastTurn && self == Place(review, section: section) && !snapshot.isTruncated
                && !snapshot.files.contains { $0.path == section.path }
        }
    }

    private var held: [Place: DiffComment] = [:]

    mutating func keep(_ comment: DiffComment?, at place: Place) { held[place] = comment }

    mutating func take(at place: Place) -> DiffComment? { held.removeValue(forKey: place) }

    mutating func drop(missingFrom snapshot: DiffSnapshot, of review: DiffReviewPreferences) {
        held = held.filter { !$0.key.isMissing(from: snapshot, of: review) }
    }
}

extension DiffReviewPane {
    func keepUnsaved() {
        guard let linesPlace else { return }
        unsaved.keep(lines?.unsavedComment, at: linesPlace)
    }

    func dropCommentsOnMissingFiles() {
        unsaved.drop(missingFrom: snapshot, of: review)
        guard !showsLines, linesPlace?.isMissing(from: snapshot, of: review) == true else { return }
        lines?.stop()
        lines = nil
        linesPlace = nil
    }

    func drawFiles() {
        guard isBeside == true else { return }
        fileList.show(snapshot.files, selected: chosenFile?.id)
    }

    var fileChoices: [PanelPicker.Choice] {
        let chosen = chosenFile?.id
        return snapshot.files.map { file in
            PanelPicker.Choice(title: file.path, isOn: file.id == chosen) { [weak self] in self?.pick(file) }
        }
    }

    func pick(_ file: DiffFile) {
        guard chosenFile?.id != file.id else { return }
        asked = nil
        review.selectedPath = file.path
        section = snapshot.section(of: file)
        drawFiles()
        drawDiff()
    }

    func togglePreview() {
        review.rendersMarkdown = review.rendersMarkdown == true ? nil : true
        drawDiff()
    }

    func fileMenu(_ file: DiffFile) -> MenuFlyout {
        let menu = MenuFlyout()
        menu.items.append(TaskActions.item(L10n.string("Copy path")) { ConversationStyle.copy(file.path) })
        menu.items.append(TaskActions.item(L10n.string("Copy diff")) { ConversationStyle.copy(file.diffText) })
        guard let url = localFile(file) else { return menu }
        menu.items.append(MenuFlyoutSeparator())
        if let openFile = context.openFile {
            menu.items.append(TaskActions.item(L10n.string("Open in Files")) { openFile(url) })
        }
        menu.items.append(TaskActions.item(L10n.string("Show in File Explorer")) { WindowsFileExplorer.reveal(url) })
        return menu
    }

    private func localFile(_ file: DiffFile) -> URL? {
        guard !reading.isRemote, let root = shown?.root ?? workspace else { return nil }
        return file.url(in: root)
    }

    private func tasksFile(_ file: DiffFile) -> URL? {
        guard !reading.isRemote, let root = shown?.root ?? workspace else { return nil }
        return PathRules.current.isRelative(file.path) ? root.appending(path: file.path) : URL(filePath: file.path)
    }

    var chosenFile: DiffFile? { snapshot.file(at: review.selectedPath, section: section) }

    func drawDiff(isNew: Bool = false) {
        guard let file = chosenFile else {
            fileTasks.show(nil)
            return forgetLines()
        }
        fileTasks.show(tasksFile(file), refresh: isNew)
        let place = markdownPlace(of: file), isRendered = review.rendersMarkdown == true
        fileHead.show(file, of: snapshot.files.count, rendered: place == nil ? nil : isRendered)
        if isRendered, let place {
            showMarkdown(file, at: place)
        } else {
            leaveMarkdown()
            showLines(file)
        }
    }

    private func markdownPlace(of file: DiffFile) -> MarkdownReviewDiff.Place? {
        guard MarkdownReviewDiff.isMarkdown(file.path), !file.isBinary, let shown, let root = shown.root ?? workspace,
              shown.scope == .lastTurn || shown.target != nil else { return nil }
        return MarkdownReviewDiff.Place(scope: shown.scope, target: shown.target,
                                        repository: shown.repository ?? root, root: root)
    }

    private func showMarkdown(_ file: DiffFile, at place: MarkdownReviewDiff.Place) {
        let sections = snapshot.files.filter { $0.path == file.path }, id = place.loadID(of: file, sections: sections)
        guard shownMarkdown != id else { return }
        leaveMarkdown()
        shownMarkdown = id
        showsLines = false
        diffSlot.child = SidePanelParts.loading(L10n.string("Loading preview…"), showsTitle: true)
        let folder = (file.url(in: place.root) ?? place.root.appending(path: file.path)).deletingLastPathComponent()
        let links = reading.isRemote ? hostLinks(from: file, in: place.root)
            : ConversationLinks(workspace: folder, openFile: context.openFile, openInPanel: context.openPage)
        markdownTask = Task { [weak self, reading] in
            let outcome = await MarkdownReviewDiff.outcome(of: file, sections: sections, at: place, using: reading)
            guard let self, self.shownMarkdown == id, !Task.isCancelled else { return }
            switch outcome {
            case let .rows(rows):
                self.log.write("review markdown: \(rows.count) rows")
                let page = MarkdownReviewPage.view(rows, name: file.path, links: links)
                self.diffSlot.child = page
                self.heldPage = (page.content as? FrameworkElement).map { HeldPage(page, holding: $0) }
            case let .unavailable(words):
                self.log.write("review markdown: unavailable")
                self.fileNote.child = PanelBand.make(words, glyph: "\u{F000}")
                self.fileNote.visibility = .visible
                self.showLines(file)
            }
        }
    }

    private func hostLinks(from file: DiffFile, in root: URL) -> ConversationLinks {
        guard case let .remote(model, taskID) = source, let open = context.openHostFile,
              let path = RemoteFileReference.hostPath(file.path, in: root) else { return ConversationLinks() }
        let shown = shownMarkdown
        return .onHost(RemoteMarkdownDocument(path: path, workspace: nil), open: open) { [weak self] picture in
            guard let self, self.shownMarkdown == shown,
                  !RemoteFileReference.isAbsolute(RemoteFileReference.path(picture, in: root)),
                  case let .success(copy) = await model.files.copy(taskID: taskID, path: picture),
                  WorkspaceFileMedia(copy)?.kind == .image else { return nil }
            return copy
        }
    }

    func leaveMarkdown() {
        markdownTask?.cancel()
        shownMarkdown = nil
        heldPage = nil
        fileNote.visibility = .collapsed
    }

    private func showLines(_ file: DiffFile) {
        let lines = lines ?? makeLines()
        let section = snapshot.section(of: file), place = UnsavedReviewComments.Place(review, section: section)
        if place != linesPlace {
            keepUnsaved()
            linesPlace = place
        }
        lines.show(file, section: section, url: localFile(file),
                   root: (shown?.root ?? workspace)?.standardizedFileURL.nativePath, unsaved: unsaved.take(at: place))
        guard !showsLines else { return }
        showsLines = true
        diffSlot.child = lines.headed
    }

    private func makeLines() -> DiffLinesView {
        let next = DiffLinesView(notes: context.notes, log: log)
        next.openFile = context.openFile
        lines = next
        return next
    }
}
