import Foundation
import UWP
import WinUI
import YardletRemote

extension DiffReviewPane {
    private static let lateDiff = Duration.seconds(2)

    func keepUnsaved() {
        guard let lines else { return }
        unsaved.edits = lines.unsavedEdits
        if let linesPlace { unsaved.keep(lines.unsavedComment, at: linesPlace) }
    }

    private func saveUnsaved() {
        guard !isStopped else { return }
        var comments = unsaved
        if let lines {
            comments.edits = lines.unsavedEdits
            if let linesPlace { comments.keep(lines.unsavedComment, at: linesPlace) }
        }
        context.keepUnsaved(comments, false)
    }

    func dropCommentsOnMissingFiles() {
        unsaved.drop(missingFrom: snapshot, of: review)
        defer { saveUnsaved() }
        guard !showsLines, linesPlace?.isMissing(from: snapshot, of: review) == true else { return }
        if let lines { unsaved.edits = lines.unsavedEdits }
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
        let menu = DesignMenus.menu(of: .changes)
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
        let name = [place.scope.rawValue, place.root.path, file.path].joined(separator: "|")
        let earlier = markdownPage.flatMap { $0.file == name ? $0.page : nil }
        if earlier == nil {
            leaveMarkdown()
            diffSlot.child = SidePanelParts.loading(L10n.string("Loading preview…"), showsTitle: true)
        }
        markdownTask?.cancel()
        shownMarkdown = id
        showsLines = false
        let folder = (file.url(in: place.root) ?? place.root.appending(path: file.path)).deletingLastPathComponent()
        let links = reading.isRemote ? hostLinks(from: file, in: place.root, on: name)
            : ConversationLinks(workspace: folder, openFile: context.openFile, openInPanel: context.openPage)
        markdownTask = Task { [weak self, reading] in
            var outcome = await MarkdownReviewDiff.outcome(of: file, sections: sections, at: place, using: reading)
            if case .unavailable = outcome, earlier != nil, self?.isAway == false {
                try? await Task.sleep(for: Self.lateDiff)
                guard !Task.isCancelled else { return }
                outcome = await MarkdownReviewDiff.outcome(of: file, sections: sections, at: place, using: reading)
            }
            guard let self, self.shownMarkdown == id, !Task.isCancelled else { return }
            switch outcome {
            case let .rows(rows):
                self.log.write("review markdown: \(rows.count) rows")
                let keyboard = KeptKeyboard(in: earlier?.view)
                let page = MarkdownReviewPage(rows, name: file.path, links: links, after: earlier)
                self.diffSlot.child = page.view
                page.takePlace()
                keyboard?.restore(in: page.view)
                self.markdownPage = (name, page)
                self.heldPage = (page.view.content as? FrameworkElement).map { HeldPage(page.view, holding: $0) }
            case let .unavailable(words):
                self.log.write("review markdown: unavailable")
                if self.isAway {
                    self.shownMarkdown = nil
                    if earlier != nil { return }
                }
                self.markdownPage = nil
                self.heldPage = nil
                self.fileNote.child = PanelBand.make(words, glyph: "\u{F000}")
                self.fileNote.visibility = .visible
                self.showLines(file)
            }
        }
    }

    private func hostLinks(from file: DiffFile, in root: URL, on page: String) -> ConversationLinks {
        guard case let .remote(model, taskID) = source, let open = context.openHostFile,
              let path = RemoteFileReference.hostPath(file.path, in: root) else { return ConversationLinks() }
        return .onHost(RemoteMarkdownDocument(path: path, workspace: nil), open: open, copy: { path, place in
            model.openCopy(of: path, taskID: taskID, in: place, doors: .thisPC)
        }) { [weak self] picture in
            await model.pictureOnceBack {
                guard let self, self.markdownPage?.file == page,
                      !RemoteFileReference.isAbsolute(RemoteFileReference.path(picture, in: root)) else { return nil }
                switch await model.files.copy(taskID: taskID, path: picture) {
                case let .success(copy) where WorkspaceFileMedia(copy)?.kind == .image: return copy
                case let .success(copy): RemoteHostFiles.discard(copy)
                case .failure(.unavailable(RemoteHostModel.notConnected)): throw WorkspaceFileError.unreached
                case .failure: break
                }
                return nil
            }
        }
    }

    func leaveMarkdown() {
        markdownTask?.cancel()
        shownMarkdown = nil
        markdownPage = nil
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
        next.unsavedEdits = unsaved.edits
        next.onTyped = { [weak self] in self?.saveUnsaved() }
        lines = next
        return next
    }
}
