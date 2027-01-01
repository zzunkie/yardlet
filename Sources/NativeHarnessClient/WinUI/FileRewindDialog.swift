import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class FileRewindDialog {
    private static let side: Double = 24
    private static let rowsWithoutScrolling = 9
    nonisolated private static let tallestList: Double = 420

    private let reviewing: FileRewindReviewing
    private let log: QAEventLog
    private let dialog = ContentDialog()
    private let content = StackPanel()
    private let list: FileRewindList
    private let scroller = ScrollViewer()
    private let reading = ConversationStyle.row([DesignProgressParts.spinner()])
    private let conflict = Border()
    private let conflictWords = StackPanel()
    private let problem = ConversationStyle.prose("", size: DesignParts.captionSize)
    private let status = DesignParts.quietWords("", size: DesignParts.captionSize)
    private lazy var again = DesignParts.button(L10n.string("Review again"), as: .quiet) { [weak self] in self?.load() }
    private lazy var cancel = DesignParts.button(L10n.string("Cancel")) { [weak self] in self?.close() }
    private lazy var confirm = DesignWaitingButton(reviewing.confirmation, as: .primary) { [weak self] in self?.apply() }
    private var place = NewPlace()
    private var isClosed = false
    private var hasPressed = false
    private var follows = 0

    init(_ reviewing: FileRewindReviewing, log: QAEventLog) {
        self.reviewing = reviewing
        self.log = log
        list = FileRewindList { [weak reviewing] path, isChosen in reviewing?.choose(path, isChosen) }
        list.onChange = { [weak self] in self?.draw() }
    }

    static func ask(_ request: FileRewindReviewing.Request, of current: @escaping @MainActor () -> TaskFileRewindActions?,
                    over owner: FrameworkElement, log: QAEventLog, closed: @escaping @MainActor () -> Void) {
        guard let actions = current(), actions.isIdle else { return }
        let reviewing = FileRewindReviewing(request, actions: actions) { current()?.isIdle == true }
        FileRewindDialog(reviewing, log: log).show(over: owner, closed: closed)
    }

    private func show(over owner: FrameworkElement, closed: @escaping @MainActor () -> Void) {
        build(over: owner.xamlRoot)
        dialog.closing.addHandler { [weak self] _, args in
            if self?.reviewing.work == .writing { args?.cancel = true }
        }
        dialog.leavesOutQuickPresses()
        dialog.begins { [weak self] in _ = try? self?.cancel.focus(.programmatic) }
        follow()
        load()
        log.write("file rewind: asks\(reviewing.isReapply ? " to reapply" : "")")
        Task {
            _ = try? await dialog.showAsync()?.get()
            isClosed = true
            log.write("file rewind: closed")
            if hasPressed { closed() }
        }
    }

    private func build(over root: XamlRoot?) {
        let scale = TextScale.shared.value, whole = Double(DesignRewindMetrics.sheetWidth)
        let width = scale.width(whole, holding: DesignParts.wordSize, atMost: whole * 1.4)
        content.width = ContentDialog.width(width - 2 * Self.side, over: root)
        content.spacing = Double(DesignSpaceMetrics.s8)
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.maxHeight = Self.listHeight(window: Double(root?.size.height ?? 0), textRatio: scale.ratio(DesignParts.wordSize))
        scroller.content = list.view
        scroller.useSystemFocusVisuals = true
        try? AutomationProperties.setName(scroller, reviewing.title)
        reading.horizontalAlignment = .center
        reading.minHeight = 60
        try? AutomationProperties.setName(reading, L10n.string("In progress"))
        conflict.background = WindowsTheme.hoverFill.brush
        conflict.borderBrush = DesignPartColors.outline.brush
        conflict.borderThickness = DesignParts.even(1)
        conflict.cornerRadius = ConversationStyle.corners(Double(DesignRadiusMetrics.row))
        conflict.padding = DesignParts.even(Double(DesignSpaceMetrics.s12) - 1)
        conflictWords.spacing = Double(DesignSpaceMetrics.s4)
        conflict.child = conflictWords
        problem.foreground = WindowsTheme.bad.brush
        let message = ConversationStyle.prose(reviewing.message, size: DesignParts.wordSize, tone: .secondary)
        for part in [message, reading, scroller, conflict, problem, status, buttons()] as [UIElement] {
            content.children.append(part)
        }

        let title = DesignParts.words("", size: Double(DesignTypeMetrics.body))
        title.textWrapping = .wrap
        title.maxLines = 0
        title.foreground = WindowsTheme.text.brush
        WholeWords.show(reviewing.title, in: title)
        dialog.title = title
        dialog.content = content
        _ = dialog.resources?.insert("ContentDialogMaxWidth", width)
        dialog.place(over: root)
    }

    private func buttons() -> UIElement {
        let row = Grid()
        row.columnSpacing = Double(DesignSpaceMetrics.s8)
        row.margin = DesignParts.sides(0, Double(DesignSpaceMetrics.s8), 0, 0)
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        for (column, button) in [(0, again), (2, cancel), (3, confirm.view)] {
            try? Grid.setColumn(button, Int32(column))
            row.children.append(button)
        }
        return row
    }

    nonisolated static func listHeight(window: Double, textRatio: Double) -> Double {
        guard window > 0 else { return tallestList }
        return min(tallestList, max(136, window - 320 * textRatio))
    }

    private func follow() {
        guard !isClosed else { return }
        follows += 1
        let follow = follows
        withObservationTracking { _ = reviewing.canApply } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, follow == self.follows else { return }
                self.follow()
                self.draw()
            }
        }
    }

    private func close() {
        guard reviewing.work != .writing else { return }
        try? dialog.hide()
    }

    private func load() {
        guard reviewing.work == .none else { return }
        if again.focusState != .unfocused { WindowKeyboard.give(again.focusState, to: cancel) }
        Task {
            await reviewing.load()
            guard !isClosed else { return }
            list.show(reviewing.review)
            scroller.isTabStop = reviewing.review.map { FileRewindList.unreachableRows(of: $0) > Self.rowsWithoutScrolling } ?? false
            place.appear()
            draw()
            log.write("file rewind: \(reviewing.review?.files.count ?? 0) files, \(reviewing.review?.skipped.count ?? 0) stay")
            say()
        }
        drawReading()
    }

    private func apply() {
        guard reviewing.canApply, place.takesPress else { return }
        hasPressed = true
        Task {
            let isRewound = await reviewing.apply { [weak self] in
                self?.follow()
                self?.draw()
            }
            log.write("file rewind: \(isRewound ? "done" : "refused")")
            guard !isRewound else {
                try? dialog.hide()
                return
            }
            draw()
            say()
        }
    }

    private func say() { ScreenReader.say(reviewing.spoken, from: cancel) }

    private func drawReading() {
        reading.visibility = .visible
        scroller.visibility = .collapsed
        again.visibility = .collapsed
        conflict.visibility = .collapsed
        problem.visibility = .collapsed
        status.visibility = .collapsed
        confirm.view.isEnabled = false
    }

    private func draw() {
        guard reviewing.work != .reading else { return drawReading() }
        let isWriting = reviewing.work == .writing
        reading.visibility = .collapsed
        scroller.visibility = reviewing.review == nil ? .collapsed : .visible
        scroller.isEnabled = !isWriting
        PressUnderWay.show(isWriting, on: cancel)
        again.visibility = reviewing.isStale ? .visible : .collapsed
        let canApply = reviewing.canApply
        if !canApply, !isWriting, confirm.view.focusState != .unfocused {
            WindowKeyboard.give(confirm.view.focusState, to: reviewing.isStale ? again : cancel)
        }
        confirm.view.isEnabled = canApply || isWriting
        confirm.isWaiting = isWriting
        conflictWords.children.clear()
        if !reviewing.conflict.isEmpty {
            let title = ConversationStyle.prose(FileRewindReviewing.conflictTitle, size: DesignParts.captionSize)
            title.foreground = WindowsTheme.warn.brush
            conflictWords.children.append(title)
            for path in reviewing.conflict.prefix(FileRewindList.conflictRows) {
                let line = DesignParts.words(path, size: DesignParts.captionSize, weight: 400)
                line.foreground = WindowsTheme.text.brush
                HoverHint.show(path, on: line)
                conflictWords.children.append(line)
            }
            let more = reviewing.conflict.count - FileRewindList.conflictRows
            if more > 0 { conflictWords.children.append(DesignParts.quietWords(FileRewindList.more(more), size: DesignParts.captionSize)) }
        }
        conflict.visibility = reviewing.conflict.isEmpty ? .collapsed : .visible
        WholeWords.show(reviewing.problem ?? "", in: problem)
        problem.visibility = reviewing.problem == nil ? .collapsed : .visible
        status.text = isWriting ? L10n.string("Changing the files…") : ""
        status.visibility = isWriting ? .visible : .collapsed
    }
}
