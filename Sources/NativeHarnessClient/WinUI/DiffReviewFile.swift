import Foundation
import UWP
import WinUI
import YardletRemote

extension DiffReviewPane {
    func drawFiles() {
        fileList.children.clear()
        for file in snapshot.files {
            fileList.children.append(fileRow(file, isSelected: file.path == review.selectedPath))
        }
    }

    private func fileRow(_ file: DiffFile, isSelected: Bool) -> UIElement {
        let grid = Grid()
        SidebarStyle.columns(grid, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        grid.columnSpacing = 8
        let badge = SidePanelParts.statusBadge(file)
        grid.children.append(badge)
        let path = SidePanelParts.path(file.path)
        try? Grid.setColumn(path, 1)
        grid.children.append(path)
        let counts = SidePanelParts.counts(added: file.additionCount, removed: file.deletionCount)
        try? Grid.setColumn(counts, 2)
        grid.children.append(counts)
        let name = L10n.format("%@, %@", file.path, file.status)
        let button = SidePanelParts.row(grid, name: name, isSelected: isSelected) { [weak self] in
            guard let self, self.review.selectedPath != file.path else { return }
            self.asked = nil
            self.review.selectedPath = file.path
            self.drawFiles()
            self.drawDiff()
        }
        SidePanelParts.offerMenu(on: button) { [weak self] in self?.fileMenu(file) }
        return button
    }

    private func fileMenu(_ file: DiffFile) -> MenuFlyout {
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

    func fitTop() {
        let isAlone = fileHead.visibility == .collapsed
        fileTop.visibility = isAlone && !fileTasks.isShown ? .collapsed : .visible
        fileTasks.view.padding = Thickness(left: 12, top: isAlone ? 6 : 0, right: 8, bottom: 6)
    }

    var chosenFile: DiffFile? { snapshot.files.first { $0.path == review.selectedPath } }

    func drawDiff(isNew: Bool = false) {
        guard let file = chosenFile else {
            fileTasks.show(nil)
            return forgetLines()
        }
        fileTasks.show(tasksFile(file), refresh: isNew)
        drawHead(file)
        if review.rendersMarkdown == true, let place = markdownPlace(of: file) {
            showMarkdown(file, at: place)
        } else {
            leaveMarkdown()
            showLines(file)
        }
    }

    func drawHead(_ file: DiffFile) {
        let offersMarkdown = markdownPlace(of: file) != nil
        fileHead.children.clear()
        fileHead.visibility = isBeside == true || offersMarkdown ? .visible : .collapsed
        fileHead.children.append(SidePanelParts.path(file.path))
        let counts = SidePanelParts.counts(added: file.additionCount, removed: file.deletionCount)
        try? Grid.setColumn(counts, 1)
        fileHead.children.append(counts)
        fitTop()
        guard offersMarkdown else { return }
        let isRendered = review.rendersMarkdown == true
        let toggle = SidePanelParts.segment(L10n.string("Rendered preview"), isOn: isRendered) { [weak self] in
            guard let self else { return }
            self.review.rendersMarkdown = self.review.rendersMarkdown == true ? nil : true
            self.drawDiff()
        }
        try? Grid.setColumn(toggle, 2)
        fileHead.children.append(toggle)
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
        diffSlot.child = SidePanelParts.loading(L10n.string("Loading preview…"))
        let folder = (file.url(in: place.root) ?? place.root.appending(path: file.path)).deletingLastPathComponent()
        let links = reading.isRemote ? hostLinks(from: file, in: place.root)
            : ConversationLinks(workspace: folder, openFile: context.openFile, openInPanel: context.openPage)
        markdownTask = Task { [weak self, reading] in
            let outcome = await MarkdownReviewDiff.outcome(of: file, sections: sections, at: place, using: reading)
            guard let self, self.shownMarkdown == id, !Task.isCancelled else { return }
            switch outcome {
            case let .rows(rows):
                self.log.write("review markdown: \(rows.count) rows")
                self.diffSlot.child = MarkdownReviewPage.view(rows, name: file.path, links: links)
            case let .unavailable(words):
                self.log.write("review markdown: unavailable")
                self.fileNote.child = SidePanelParts.notice(words)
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
        fileNote.visibility = .collapsed
    }

    private func showLines(_ file: DiffFile) {
        let lines = lines ?? makeLines()
        lines.show(file, url: localFile(file), root: (shown?.root ?? workspace)?.standardizedFileURL.nativePath)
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
