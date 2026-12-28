import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class FileRestoreDialog {
    private static let width: Double = 440
    private let files: Files
    private let log: QAEventLog
    private let dialog = ContentDialog()
    private let picker = ComboBox()
    private let previewButton = Button()
    private let details = StackPanel()
    private let restoreButton = Button()
    private let question = ConversationStyle.prose("", size: ConversationStyle.calloutSize)
    private let cancel = Button()
    private let problem = ConversationStyle.prose("", size: ConversationStyle.calloutSize)
    private var points: [ClaudeConversationPoint] = []
    private var preview: FileRewindPreview?
    private var result: HarnessFileRewindResult?
    private var error: String?
    private var isBusy = true
    private var choices = 0
    private var isAsking = false
    private var questionPlace = NewPlace()

    struct Files {
        var host: (@MainActor () -> String)?
        let points: @MainActor () async throws -> [ClaudeConversationPoint]
        let preview: @MainActor (String) async throws -> FileRewindPreview
        let restore: @MainActor (FileRewindPreview) async throws -> HarnessFileRewindResult

        @MainActor static func here(_ session: SessionRecord, in model: AppModel) -> Files {
            Files(points: { try await model.loadClaudeFilePoints(in: session) },
                  preview: { try await model.previewClaudeFiles(pointID: $0, in: session) },
                  restore: { try await model.restoreClaudeFiles($0) })
        }

        @MainActor static func onHost(_ model: RemoteHostModel, taskID: String, session: SessionRecord) -> Files {
            Files(host: { model.name }, points: { try await model.filePoints(in: taskID) },
                  preview: { try await model.previewFiles($0, in: taskID, session: session) },
                  restore: { try await model.restoreFiles($0, in: taskID) })
        }
    }

    init(_ files: Files, log: QAEventLog) {
        self.files = files
        self.log = log
    }

    func show(in owner: FrameworkElement) {
        let content = StackPanel()
        content.spacing = 12
        content.width = ContentDialog.width(Self.width, over: owner.xamlRoot)
        picker.header = L10n.string("Conversation checkpoint")
        picker.horizontalAlignment = .stretch
        picker.selectionChanged.addHandler { [weak self] _, _ in self?.chosen() }
        previewButton.content = L10n.string("Preview file changes")
        previewButton.click.addHandler { [weak self] _, _ in self?.loadPreview() }
        details.spacing = 6
        let scroller = ScrollViewer()
        scroller.maxHeight = 240
        scroller.verticalScrollBarVisibility = .auto
        scroller.content = details
        restoreButton.content = L10n.string("Restore these files")
        restoreButton.click.addHandler { [weak self] _, _ in self?.askToRestore() }
        cancel.content = L10n.string("Cancel")
        cancel.click.addHandler { [weak self] _, _ in self?.ask(false) }
        let buttons = ConversationStyle.row([restoreButton, cancel], spacing: 8)
        problem.foreground = ConversationStyle.red.solid.brush
        for element in [picker, previewButton, scroller, question, buttons, problem] as [UIElement] { content.children.append(element) }

        dialog.title = L10n.string("Restore files")
        dialog.content = content
        dialog.closeButtonText = L10n.string("Close")
        dialog.place(over: owner.xamlRoot)
        dialog.closing.addHandler { [weak self] _, args in
            if self?.isRestoring == true { args?.cancel = true }
        }
        draw()
        log.write("restore files: shown")
        Task { await loadPoints() }
        Task {
            _ = try? await dialog.showAsync()?.get()
            log.write("restore files: closed")
        }
    }

    private var isRestoring = false

    private func loadPoints() async {
        do {
            points = try await files.points().reversed()
        } catch {
            self.error = error.localizedDescription
        }
        log.write("restore files: \(points.count) checkpoints")
        isBusy = false
        for point in points { picker.items.append(point.title) }
        if !points.isEmpty { picker.selectedIndex = 0 }
        draw()
    }

    private func chosen() {
        choices += 1
        isAsking = false
        preview = nil
        result = nil
        error = nil
        draw()
    }

    private func loadPreview() {
        let index = Int(picker.selectedIndex)
        guard !isBusy, points.indices.contains(index) else { return }
        let point = points[index], choice = choices
        isBusy = true
        isAsking = false
        error = nil
        result = nil
        draw()
        Task {
            defer {
                isBusy = false
                draw()
            }
            do {
                let next = try await files.preview(point.id)
                guard choice == choices else { return }
                preview = next
                log.write("restore files: \(next.result.filesChanged?.count ?? 0) would change")
            } catch {
                if choice == choices { self.error = error.localizedDescription }
            }
        }
    }

    private func askToRestore() {
        guard files.host != nil else { return restore() }
        guard isAsking else { return ask(true) }
        if questionPlace.takesPress { restore() }
    }

    private func ask(_ asks: Bool) {
        isAsking = asks
        WholeWords.show(files.host.map { L10n.format("This changes files on %@.", $0()) } ?? "", in: question)
        draw()
        guard asks else { return }
        questionPlace.appear()
        _ = try? cancel.focus(.programmatic)
    }

    private func restore() {
        guard !isBusy, let preview else { return }
        isAsking = false
        isBusy = true
        isRestoring = true
        error = nil
        draw()
        Task {
            defer {
                isBusy = false
                isRestoring = false
                draw()
            }
            do {
                result = try await files.restore(preview)
                log.write("restore files: restored")
            } catch {
                self.error = error.localizedDescription
                self.preview = nil
            }
        }
    }

    private func draw() {
        let hasPoints = !points.isEmpty
        picker.visibility = hasPoints ? .visible : .collapsed
        picker.isEnabled = !isBusy
        previewButton.visibility = picker.visibility
        previewButton.isEnabled = !isBusy
        details.children.clear()
        if !hasPoints, !isBusy, error == nil {
            details.children.append(Self.words(L10n.string("No saved conversation checkpoints are available.")))
        }
        if isBusy { details.children.append(ConversationStyle.spinner(size: 16)) }
        if let shown = result ?? preview?.result { describe(shown) }
        let canRestore = result == nil && preview?.result.canRewind == true && preview?.result.filesChanged != nil
        restoreButton.visibility = canRestore ? .visible : .collapsed
        restoreButton.isEnabled = !isBusy
        question.visibility = canRestore && isAsking ? .visible : .collapsed
        cancel.visibility = question.visibility
        WholeWords.show(error ?? "", in: problem)
        problem.visibility = error == nil ? .collapsed : .visible
    }

    private func describe(_ shown: HarnessFileRewindResult) {
        if result?.isRestored == true {
            details.children.append(ConversationStyle.prose(L10n.string("Files restored."), size: ConversationStyle.calloutSize))
        }
        if let error = shown.error { details.children.append(Self.words(error)) }
        if let files = shown.filesChanged {
            if files.isEmpty { details.children.append(Self.words(L10n.string("No file changes."))) }
            for file in files {
                let line = ConversationStyle.text(file, size: ConversationStyle.captionSize, tone: .secondary)
                line.fontFamily = ConversationStyle.codeFont()
                line.textWrapping = .wrapWholeWords
                line.maxLines = 2
                details.children.append(line)
            }
        }
        for line in [shown.changedLines, shown.skippedLinksText].compactMap(\.self) { details.children.append(Self.words(line)) }
        if shown.inFlight == true { details.children.append(Self.words(L10n.string("File restore is still running."))) }
    }

    private static func words(_ text: String) -> TextBlock {
        ConversationStyle.prose(text, size: ConversationStyle.captionSize, tone: .secondary)
    }
}
