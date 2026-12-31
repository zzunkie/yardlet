import Foundation
@preconcurrency import SwiftTerm
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class TerminalGridView {
    struct Cell: Equatable {
        var width: Double
        var height: Double
        var hangulSpacing: Int32
    }

    private struct Row {
        let view: Grid
        var content = TerminalRowContent()
    }

    private static let padding = Thickness(left: 10, top: 0, right: 10, bottom: 8)
    private static let frame: Duration = .milliseconds(16)
    private static let longestRest: Duration = .milliseconds(200)
    private static let wheelLines = 3.0
    private static let edgePause: Duration = .milliseconds(50)
    private static let quiet: Duration = .milliseconds(600)

    let view = Grid()
    let session: NativeTerminalSession
    var windowHandle: @MainActor () -> UInt64 = { 0 }
    var openLink: @MainActor (URL) -> Void = { _ in }
    var canOpenLink: @MainActor (URL) -> Bool = { _ in true }
    var wayOut: String?
    var leavesToWindow: @MainActor (TerminalKeys.Press) -> Bool = { _ in false }
    var attachSelection: (@MainActor (String) -> Void)?
    var confirmPaste: (@MainActor (TerminalPaste, @escaping @MainActor () -> Void) -> Void)?
    private let screen = Grid()
    private let lines = StackPanel()
    private let marks = Grid()
    let links = TerminalLinkMarks()
    private let cursor = Border()
    private let cursorText = TextBlock()
    private let cursorFade = TerminalCursorFade()
    private let composing = Border()
    private let composingText = TextBlock()
    private let input = TextBox()
    private let thumb = Border()
    private let failure = ComposerParts.label("", size: 12.5, color: TerminalColors.text, weight: 400)
    private var fontSize: Double { CodeFont.shared.size(12) }
    private(set) var cell: Cell?
    private var measuredScale = 1.0
    private var followsRoot = false
    private var rows: [Row] = []
    private var visibleRows = 24
    private(set) var top = 0
    private var followsEnd = true
    private var wholeFrames = TerminalWholeFrames()
    private lazy var pace = RedrawPace(from: Self.frame, to: Self.longestRest, after: Self.frame) { [view] in
        WindowCover.shared.isBehind(view)
    }
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused {
                cursorFade.show(false, on: cursor)
            } else {
                setNeedsDraw()
                sayMissedOutput()
            }
        }
    }
    private var isAttached = false
    private var viewer: TerminalViewer { .view(ObjectIdentifier(self)) }
    private var isFocused = false
    private var focusesWhenLoaded = false
    private var typing = TerminalTyping()
    private weak var drawnTerminal: Terminal?
    private var drawnShape: (columns: Int, isAlternate: Bool)?
    private var selection: TerminalSelection?
    private var isSelecting = false
    private var pressedButton: Int?
    private var holdsMenu = false
    private var clicks = RemotePageClicks()
    private var dragPoint: WindowsFoundation.Point?
    private var edgeScroll: Task<Void, Never>?
    private var pointed: (row: Int, column: Int)?
    private var findsLinks = false
    private var wheel = TerminalWheel()
    private var thumbDrag: (y: Double, top: Int)?
    private var speech = TerminalSpeech()
    private var quietAt = ContinuousClock.now
    private var isWaitingForQuiet = false

    init(session: NativeTerminalSession) {
        self.session = session
        view.background = TerminalColors.background.brush
        screen.margin = Self.padding
        screen.isHitTestVisible = false
        for layer in [lines, marks, links.view] as [FrameworkElement] {
            layer.horizontalAlignment = .stretch
            layer.verticalAlignment = .top
            screen.children.append(layer)
        }
        makeCursor()
        makeInput()
        makeThumb()
        view.children.append(screen)
        makeFailure()
        view.children.append(thumb)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        view.loaded.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.followRoot()
            self.fit()
            guard self.focusesWhenLoaded else { return }
            self.focusesWhenLoaded = false
            if !WindowKeyboard.waits(for: self.view, isNew: true, { [weak self] in self?.focus() }) { self.focus() }
        }
        handlePointer()
        view.contextFlyout = menu()
        CodeFont.shared.follow(self) { [weak self] in self?.followFont() }
    }

    private func followFont() {
        for block in [cursorText, composingText] { CodeFont.shared.apply(to: block, size: 12) }
        input.fontFamily = CodeFont.shared.family()
        input.fontSize = fontSize
        forgetRows()
        fit()
        setNeedsDraw()
    }

    private func followRoot() {
        guard !followsRoot, let root = view.xamlRoot else { return }
        followsRoot = true
        root.changed.addHandler { [weak self] _, _ in
            guard let self, let scale = self.view.xamlRoot?.rasterizationScale, scale != self.measuredScale else { return }
            self.fit()
        }
    }

    private func forgetRows() {
        lines.children.clear()
        rows = []
        cell = nil
    }

    func attach() {
        isAttached = true
        session.show(on: self, .init(changed: { [weak self] in self?.outputChanged() },
                                     copy: { _ = ConversationStyle.copy($0) }, ring: { WindowsBeep.refuse() }))
        showFailure()
        fit()
        setNeedsDraw()
        #if DEBUG
        QATerminalPointer.start(on: self)
        #endif
    }

    func takeSize() {
        fit()
        if isAttached { session.bringForward(viewer) }
    }

    func detach() {
        isAttached = false
        focusesWhenLoaded = false
        isSelecting = false
        pointerLeft()
        cursorFade.show(false, on: cursor)
        session.hide(from: self)
    }

    func focus(by state: FocusState = .programmatic) { focusesWhenLoaded = (try? input.focus(state)) != true }

    static func isInput(_ element: Control?) -> Bool {
        (element as? TextBox).flatMap { try? AutomationProperties.getAutomationId($0) } == inputID
    }

    private static let inputID = "YardletTerminalInput"

    private var terminal: Terminal { session.screen.terminal }

    private var firstRow: Int { terminal.buffer.totalLinesTrimmed }

    private var endTop: Int { firstRow + terminal.getTopVisibleRow() }

    private var lastTop: Int {
        endTop + Self.firstShownRow(cursor: terminal.getCursorLocation().y, of: terminal.rows, visible: visibleRows)
    }

    nonisolated static func firstShownRow(cursor: Int, of rows: Int, visible: Int) -> Int {
        rows > visible ? min(max(0, cursor - visible + 1), rows - visible) : 0
    }

    private func makeText(_ size: Double) -> TextBlock {
        let block = TextBlock()
        block.fontFamily = ConversationStyle.codeFont()
        block.fontSize = size
        block.textWrapping = .noWrap
        block.isTextSelectionEnabled = false
        block.horizontalAlignment = .left
        block.verticalAlignment = .top
        return block
    }

    private func place(_ element: FrameworkElement, column: Int, row: Int, cell: Cell) {
        element.margin = Thickness(left: Double(column) * cell.width, top: Double(row) * cell.height, right: 0, bottom: 0)
    }

    private func makeCursor() {
        for (frame, text) in [(cursor, cursorText), (composing, composingText)] {
            text.fontFamily = ConversationStyle.codeFont()
            text.fontSize = fontSize
            text.lineStackingStrategy = .blockLineHeight
            frame.child = text
            frame.horizontalAlignment = .left
            frame.verticalAlignment = .top
            frame.visibility = .collapsed
            screen.children.append(frame)
        }
        cursor.borderBrush = WindowsTheme.accent.brush
        cursorText.foreground = TerminalColors.background.brush
        composing.background = TerminalColors.background.brush
        composing.borderBrush = WindowsTheme.accent.brush
        composing.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        composingText.foreground = TerminalColors.text.brush
    }

    private func makeFailure() {
        WholeWords.wrap(failure)
        failure.textAlignment = .center
        failure.horizontalAlignment = .center
        failure.maxWidth = 460
        failure.margin = Thickness(left: 20, top: 8, right: 20, bottom: 8)
        failure.isHitTestVisible = false
        failure.visibility = .collapsed
        view.children.append(failure)
    }

    private func showFailure() {
        let words = session.startFailure.map { L10n.string("The terminal couldn't start.") + "\n" + $0 } ?? ""
        guard WholeWords.plain(failure.text) != words else { return }
        WholeWords.show(words, in: failure)
        failure.visibility = words.isEmpty ? .collapsed : .visible
    }

    private func makeInput() {
        try? AutomationProperties.setAutomationId(input, Self.inputID)
        try? AutomationProperties.setName(input, L10n.string("Terminal"))
        tellTheWayOut()
        input.fontFamily = ConversationStyle.codeFont()
        input.fontSize = fontSize
        input.width = 320
        input.minHeight = 0
        input.minWidth = 0
        input.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        input.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        input.horizontalAlignment = .left
        input.verticalAlignment = .top
        input.opacity = 0
        input.isHitTestVisible = false
        input.isSpellCheckEnabled = false
        input.isTextPredictionEnabled = false
        input.contextFlyout = nil
        screen.children.append(input)
        HeldKeys.repeats(in: input, as: .terminal)
        input.gotFocus.addHandler { [weak self] _, _ in self?.focusChanged(true) }
        input.lostFocus.addHandler { [weak self] _, _ in self?.focusChanged(false) }
        input.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            if args.key == .control { self.followLink(true) }
            if self.press(args.key.rawValue, isHeld: args.keyStatus.wasKeyDown) { args.handled = true }
        }
        input.previewKeyUp.addHandler { [weak self] _, args in
            if args?.key == .control { self?.followLink(false) }
        }
        input.textCompositionStarted.addHandler { [weak self] _, args in
            guard let args else { return }
            self?.composed(at: args.startIndex, count: args.length)
        }
        input.textCompositionChanged.addHandler { [weak self] _, args in
            guard let args else { return }
            self?.composed(at: args.startIndex, count: args.length)
        }
        input.textCompositionEnded.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.typing.endComposition()
            self.sendTyped()
        }
        input.textChanged.addHandler { [weak self] _, _ in self?.sendTyped() }
    }

    private func tellTheWayOut() {
        if let wayOut {
            try? AutomationProperties.setHelpText(input, wayOut)
            return
        }
        let way = WindowsShortcut.toggleTerminal.keys.map {
            L10n.format("Press %@ to hide the terminal and return to the message.", $0)
        }
        try? AutomationProperties.setHelpText(input, way ?? "")
    }

    private func focusChanged(_ isFocused: Bool) {
        self.isFocused = isFocused
        if isFocused { tellTheWayOut() }
        terminal.setTerminalFocus(isFocused)
        if isFocused { sayMissedOutput() } else { finishTyping() }
        setNeedsDraw()
    }

    private func composed(at start: Int32, count: Int32) {
        typing.compose(at: Int(start), count: Int(count))
        sendTyped()
    }

    private func sendTyped() {
        let words = typing.take(from: input.text)
        if !words.isEmpty { send(Array(words.replacingOccurrences(of: "\n", with: "\r").utf8)) }
        setNeedsDraw()
        guard typing.composition == nil, !input.text.isEmpty else { return }
        Task { [weak self] in
            guard let self, self.typing.composition == nil, !self.input.text.isEmpty else { return }
            let rest = self.typing.take(from: self.input.text)
            if !rest.isEmpty { self.send(Array(rest.utf8)) }
            self.input.text = ""
            self.typing.reset()
        }
    }

    private func finishTyping() {
        typing.endComposition()
        sendTyped()
    }

    private var cursorRow: Int { endTop + terminal.getCursorLocation().y }

    private func outputChanged() {
        showFailure()
        setNeedsDraw()
        guard speech.isFollowing else { return }
        quietAt = .now + Self.quiet
        guard !isWaitingForQuiet else { return }
        isWaitingForQuiet = true
        Task { [weak self] in
            while let left = self.map({ ContinuousClock.now.duration(to: $0.quietAt) }), left > .zero {
                try? await Task.sleep(for: left)
            }
            self?.sayOutput()
        }
    }

    private func sayOutput() {
        isWaitingForQuiet = false
        guard ScreenReader.isListening, !terminal.isCurrentBufferAlternate else { return speech.stop() }
        guard isFocused, !isPaused, ScreenReader.isInFront(input) else { return }
        let cursor = cursorRow
        guard let rows = speech.rows(upTo: cursor, isBlank: text(in: cursor...cursor).isEmpty) else { return }
        ScreenReader.say(text(in: rows), from: input, about: .terminal)
    }

    private func sayMissedOutput() {
        if speech.isFollowing, !isWaitingForQuiet { sayOutput() }
    }

    private func text(in rows: ClosedRange<Int>) -> String {
        let lines = TerminalSelection(TerminalSelection.Place(row: rows.lowerBound, column: 0)
            ..< TerminalSelection.Place(row: rows.upperBound, column: terminal.cols))
        return TerminalSpeech.words(lines.text(in: terminal))
    }

    private func followOutput() {
        if ScreenReader.isListening, !terminal.isCurrentBufferAlternate {
            speech.entered(at: cursorRow)
        } else {
            speech.stop()
        }
    }

    private func send(_ bytes: [UInt8]) {
        if bytes == [0x0D] { followOutput() }
        selection = nil
        followsEnd = true
        session.type(bytes, from: viewer)
        setNeedsDraw()
    }

    func tap(_ key: Int32) {
        guard case let .send(bytes)? = TerminalKeys.action(for: TerminalKeys.Press(key: key), hasSelection: false,
                                                           applicationCursor: terminal.applicationCursor) else { return }
        finishTyping()
        send(bytes)
    }

    private func press(_ key: Int32, isHeld: Bool) -> Bool {
        let requests = TerminalKeys.Requests(
            keyReports: !terminal.keyboardEnhancementFlags.isDisjoint(with: [.disambiguate, .reportAllKeys]),
            keyRecords: session.takesKeyRecords)
        guard let press = TaskKeys.terminalPress(key), !typing.keeps(press), !leavesToWindow(press),
              let action = TerminalKeys.action(for: press, hasSelection: press.isCopy && selectedText != nil,
                                               applicationCursor: terminal.applicationCursor, requests: requests,
                                               letter: letter(of: press),
                                               table: WindowsShortcutPreferences.shared.table) else { return false }
        switch action {
        case .send, .paste: finishTyping()
        default: break
        }
        if !isHeld || action != .paste || takesPaste { perform(action) }
        return true
    }

    private func letter(of press: TerminalKeys.Press) -> TerminalKeys.Letter {
        guard press.control || press.alt else { return .init() }
        return .init(character: WindowsKeyboardLayout.character(of: press.key, shift: press.shift),
                     isAltGr: press.control && press.alt
                         && WindowsKeyboardLayout.character(of: press.key, shift: press.shift, altGr: true) != nil)
    }

    private func perform(_ action: TerminalKeys.Action) {
        switch action {
        case let .send(bytes): send(bytes)
        case .copy: copy()
        case .paste: paste()
        case .selectAll: selectAll()
        case .attachSelection: attachSelected()
        case let .scrollPages(pages): scroll(by: pages * max(1, rows.count - 1))
        case let .scrollLines(lines): scroll(by: lines)
        case let .scrollToEnd(isTop): scroll(by: isTop ? firstRow - lastTop : lastTop - top)
        }
    }

    var selectedText: String? {
        guard let selection, !selection.isEmpty else { return nil }
        let text = selection.text(in: terminal)
        return text.isEmpty ? nil : text
    }

    private func copy() {
        if let selectedText, !ConversationStyle.copy(selectedText) { return }
        selection = nil
        setNeedsDraw()
    }

    private var canAttach: Bool { attachSelection != nil && TerminalSharingPreference.isOn() }

    private func attachSelected() {
        guard canAttach else { return }
        guard let selectedText else { return WindowsBeep.refuse() }
        attachSelection?(selectedText)
    }

    private var takesPaste: Bool { session.isRunning || session.isStarting }

    private func paste() {
        guard takesPaste else { return WindowsBeep.refuse() }
        guard let text = WindowsClipboard.text(window: windowHandle()) else { return pasteFiles() }
        let paste = TerminalPaste(text)
        guard let confirmPaste, paste.runsLines(bracketed: terminal.bracketedPasteMode) else { return send(paste) }
        let generation = session.generation
        confirmPaste(paste) { [weak self] in
            guard let self, self.session.generation == generation else { return }
            self.send(paste)
            self.focus()
        }
    }

    private func pasteFiles() {
        let files = session.hosting == nil ? WindowsClipboard.files(window: windowHandle()) : []
        guard !files.isEmpty, let shell = session.shellInFront else { return WindowsBeep.refuse() }
        send(TerminalPaste(shell.words(for: files)))
    }

    private func send(_ paste: TerminalPaste) {
        send(paste.bytes(bracketed: terminal.bracketedPasteMode))
        if paste.leavesOutControls { session.tell(L10n.string("Control characters in the pasted text were left out.")) }
    }

    private func selectAll() {
        let end = endTop + terminal.rows - 1
        selection = TerminalSelection(TerminalSelection.Place(row: firstRow, column: 0)
            ..< TerminalSelection.Place(row: end, column: terminal.cols))
        setNeedsDraw()
    }

    private func clear() {
        session.clear(from: viewer)
        selection = nil
        followsEnd = true
        setNeedsDraw()
    }

    private func scroll(by lines: Int) {
        let last = lastTop
        top = min(max(top + lines, firstRow), last)
        followsEnd = top == last
        setNeedsDraw()
    }

    private func menu() -> MenuFlyout {
        let menu = MenuFlyout()
        menu.opening.addHandler { [weak self] sender, _ in
            guard let self, let menu = sender as? MenuFlyout else { return }
            menu.items.clear()
            self.fill(menu)
        }
        return menu
    }

    private func fill(_ menu: MenuFlyout) {
        func add(_ title: String, enabled: Bool = true, _ action: @escaping @MainActor () -> Void) {
            let entry = TaskActions.item(L10n.string(title), action: action)
            entry.isEnabled = enabled
            menu.items.append(entry)
        }
        let selected = selectedText
        if canAttach {
            add("Attach Selection to Message", enabled: selected != nil) { [weak self] in self?.attachSelected() }
            menu.items.append(MenuFlyoutSeparator())
        }
        add("Copy", enabled: selected != nil) { [weak self] in self?.copy() }
        add("Paste", enabled: takesPaste) { [weak self] in self?.paste() }
        add("Select All") { [weak self] in self?.selectAll() }
        menu.items.append(MenuFlyoutSeparator())
        add("Clear") { [weak self] in self?.clear() }
    }

    private func measure() -> Cell? {
        let block = makeText(fontSize), count = 80
        block.text = String(repeating: "0", count: count)
        try? block.measure(.init(width: .infinity, height: .infinity))
        let width = Double(block.desiredSize.width) / Double(count)
        guard width > 0 else { return nil }
        return Cell(width: width, height: rowHeight(Double(block.desiredSize.height)), hangulSpacing: hangulWidth(width))
    }

    private func rowHeight(_ textHeight: Double) -> Double {
        let bundledBlockHeight = 1.32
        let height = CodeFont.shared.value.name.isEmpty ? CodeFont.shared.shownSize(12) * bundledBlockHeight : textHeight
        return max(1, (height * measuredScale).rounded(.down) / measuredScale)
    }

    private func hangulWidth(_ cellWidth: Double) -> Int32 {
        let block = makeText(fontSize)
        block.text = String(repeating: "가", count: 80)
        try? block.measure(.init(width: .infinity, height: .infinity))
        let advance = Double(block.desiredSize.width) / 80
        return Int32(((cellWidth * 2 - advance) / CodeFont.shared.shownSize(12) * 1_000).rounded())
    }

    func fit() {
        if let scale = view.xamlRoot?.rasterizationScale, scale != measuredScale {
            measuredScale = scale
            forgetRows()
        }
        if cell == nil { cell = measure() }
        guard let cell, view.actualWidth > 0, view.actualHeight > 0 else { return }
        let width = view.actualWidth - Self.padding.left - Self.padding.right
        let height = view.actualHeight - Self.padding.top - Self.padding.bottom
        visibleRows = max(2, Int(height / cell.height))
        if isAttached { session.requestSoon(viewer, columns: Int(width / cell.width), rows: visibleRows) }
        setNeedsDraw()
    }

    private func setNeedsDraw() {
        guard !isPaused else { return }
        pace.drawSoon { [weak self] in
            guard let self, !self.isPaused else { return }
            guard !self.wholeFrames.waits(isOpen: self.terminal.synchronizedOutputActive, now: .now) else {
                return self.setNeedsDraw()
            }
            self.pace.draw { self.draw() }
        }
    }

    private func draw() {
        guard let cell else { return }
        let terminal = terminal
        if drawnTerminal !== terminal {
            drawnTerminal = terminal
            selection = nil
            isSelecting = false
            followsEnd = true
        }
        let shape = (columns: terminal.cols, isAlternate: terminal.isCurrentBufferAlternate)
        if let drawnShape, drawnShape != shape {
            selection = nil
            isSelecting = false
        }
        drawnShape = shape
        let last = lastTop, shown = min(terminal.rows, visibleRows), before = top
        top = followsEnd ? last : min(max(top, firstRow), last)
        var hasChanged = top != before
        moveRows(by: TerminalRowContent.shift(from: before, to: top, rows: rows.count))
        while rows.count < shown {
            let row = Grid()
            row.height = cell.height
            lines.children.append(row)
            rows.append(Row(view: row))
        }
        while rows.count > shown {
            rows.removeLast()
            lines.children.removeAtEnd()
        }
        for index in rows.indices {
            let content = TerminalRowContent(line: terminal.getScrollInvariantLine(row: top + index), columns: terminal.cols,
                                             character: terminal.getCharacter(for:))
            guard content != rows[index].content else { continue }
            hasChanged = true
            rows[index].content = content
            fill(rows[index].view, with: content, cell: cell)
        }
        drawSelection(cell)
        if hasChanged, !links.spans.isEmpty { showLink() }
        drawCursor(cell)
        drawThumb()
    }

    private func moveRows(by shift: Int) {
        for _ in 0..<abs(shift) {
            let row = shift > 0 ? rows.removeFirst() : rows.removeLast()
            if shift > 0 {
                lines.children.removeAt(0)
                lines.children.append(row.view)
                rows.append(row)
            } else {
                lines.children.removeAtEnd()
                lines.children.insertAt(0, row.view)
                rows.insert(row, at: 0)
            }
        }
    }

    private func fill(_ row: Grid, with content: TerminalRowContent, cell: Cell) {
        row.children.clear()
        for fill in content.fills {
            let block = Border()
            block.horizontalAlignment = .left
            block.width = Double(fill.count) * cell.width
            block.background = TerminalColors.brush(fill.ink)
            place(block, column: fill.column, row: 0, cell: cell)
            row.children.append(block)
        }
        for segment in content.segments {
            let block = makeText(fontSize)
            block.lineHeight = cell.height
            block.lineStackingStrategy = .blockLineHeight
            if segment.kind == .hangul { block.characterSpacing = cell.hangulSpacing }
            if segment.pieces.count == 1, let piece = segment.pieces.first, !piece.style.drawsBlanks {
                block.text = piece.text
                block.foreground = TerminalColors.brush(piece.style.ink, isDim: piece.style.isDim)
                if piece.style.isBold { block.fontWeight = UWP.FontWeight(weight: 700) }
                if piece.style.isItalic { block.fontStyle = .italic }
            } else {
                for piece in segment.pieces { block.inlines.append(run(piece)) }
            }
            place(block, column: segment.column, row: 0, cell: cell)
            row.children.append(block)
        }
    }

    private func run(_ piece: TerminalRowContent.Piece) -> Run {
        let run = Run()
        run.text = piece.text
        run.foreground = TerminalColors.brush(piece.style.ink, isDim: piece.style.isDim)
        if piece.style.isBold { run.fontWeight = UWP.FontWeight(weight: 700) }
        if piece.style.isItalic { run.fontStyle = .italic }
        let marks = (piece.style.isUnderlined ? UWP.TextDecorations.underline.rawValue : 0)
            | (piece.style.isStruck ? UWP.TextDecorations.strikethrough.rawValue : 0)
        if marks != 0 { run.textDecorations = UWP.TextDecorations(rawValue: marks) }
        return run
    }

    private func drawSelection(_ cell: Cell) {
        marks.children.clear()
        guard let selection, !selection.isEmpty else { return }
        for index in rows.indices {
            guard let columns = selection.columns(in: top + index, width: terminal.cols) else { continue }
            let mark = Border()
            mark.background = TerminalColors.selection.brush
            mark.horizontalAlignment = .left
            mark.verticalAlignment = .top
            mark.width = Double(columns.count) * cell.width
            mark.height = cell.height
            place(mark, column: columns.lowerBound, row: index, cell: cell)
            marks.children.append(mark)
        }
    }

    private func drawCursor(_ cell: Cell) {
        let place = terminal.getCursorLocation()
        let column = min(place.x, terminal.cols - 1), row = place.y + endTop - top
        let isInView = rows.indices.contains(row)
        let words = typing.composing(in: input.text)
        composing.visibility = isInView && !words.isEmpty ? .visible : .collapsed
        if isInView {
            for element in [cursor, composing, input] as [FrameworkElement] { self.place(element, column: column, row: row, cell: cell) }
        }
        guard isInView, session.isRunning, !session.screen.isCursorHidden, words.isEmpty else {
            composingText.text = words
            composingText.lineHeight = cell.height
            cursor.visibility = .collapsed
            cursorFade.show(false, on: cursor)
            return
        }
        let data = terminal.getCharData(col: column, row: place.y)
        cursor.visibility = .visible
        let look = TerminalCursorLook(isFocused ? terminal.options.cursorStyle : .steadyBlock)
        let frame = look.frame(width: cell.width * Double(max(1, data?.width ?? 1)), height: cell.height)
        cursor.margin.top += frame.top
        cursor.width = frame.width
        cursor.height = frame.height
        cursorFade.show(look.blinks, on: cursor)
        cursor.background = isFocused ? WindowsTheme.accent.brush : SidebarStyle.clear
        let line = isFocused ? 0.0 : 1.0
        cursor.borderThickness = Thickness(left: line, top: line, right: line, bottom: line)
        cursorText.lineHeight = cell.height
        let character = data.map(terminal.getCharacter(for:)) ?? " "
        cursorText.text = isFocused && look.shape == .block && character != "\0" ? String(character) : ""
    }

    private func makeThumb() {
        thumb.width = 6
        thumb.cornerRadius = ComposerParts.corners(3)
        thumb.background = WindowsTheme.strongSeparator.brush
        thumb.horizontalAlignment = .right
        thumb.verticalAlignment = .top
        thumb.visibility = .collapsed
        thumb.pointerPressed.addHandler { [weak self] _, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.view), point.properties.isLeftButtonPressed,
                  (try? self.thumb.capturePointer(args.pointer)) == true else { return }
            self.thumbDrag = (Double(point.position.y), self.top)
            args.handled = true
        }
        thumb.pointerMoved.addHandler { [weak self] _, args in
            guard let self, let args, let drag = self.thumbDrag, let point = try? args.getCurrentPoint(self.view) else { return }
            let total = self.lastTop - self.firstRow + self.rows.count
            let moved = (Double(point.position.y) - drag.y) / max(1, self.view.actualHeight) * Double(total)
            self.scroll(by: drag.top + Int(moved.rounded()) - self.top)
            args.handled = true
        }
        thumb.pointerReleased.addHandler { [weak self] _, args in
            guard let self, let args, self.thumbDrag != nil else { return }
            _ = try? self.thumb.releasePointerCapture(args.pointer)
            self.thumbDrag = nil
            args.handled = true
        }
        thumb.pointerCaptureLost.addHandler { [weak self] _, _ in self?.thumbDrag = nil }
    }

    private func drawThumb() {
        let hidden = lastTop - firstRow, total = hidden + rows.count
        guard hidden > 0, view.actualHeight > 0 else {
            thumb.visibility = .collapsed
            return
        }
        let height = max(24, view.actualHeight * Double(rows.count) / Double(total))
        thumb.height = height
        let offset = (view.actualHeight - height) * Double(top - firstRow) / Double(hidden)
        thumb.margin = Thickness(left: 0, top: offset, right: 2, bottom: 0)
        thumb.visibility = .visible
    }

    private func handlePointer() {
        view.pointerPressed.addHandler { [weak self] _, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.screen) else { return }
            self.focus(by: .pointer)
            self.holdsMenu = false
            let properties = point.properties
            let button: Int
            if properties?.isLeftButtonPressed == true {
                button = 0
            } else if properties?.isMiddleButtonPressed == true {
                button = 1
            } else if properties?.isRightButtonPressed == true, let place = self.cell(at: point.position), self.takesMouse(at: place) {
                button = 2
                self.holdsMenu = true
            } else {
                return
            }
            args.handled = true
            self.finishTyping()
            _ = try? self.view.capturePointer(args.pointer)
            self.pointerPressed(at: point.position, button: button)
        }
        view.contextRequested.addHandler { [weak self] _, args in
            guard let self, let args, self.holdsMenu else { return }
            self.holdsMenu = false
            var place = WindowsFoundation.Point(x: 0, y: 0)
            if (try? args.tryGetPosition(self.view, &place)) == true { args.handled = true }
        }
        view.pointerMoved.addHandler { [weak self] _, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.screen) else { return }
            guard self.isSelecting || self.pressedButton != nil else { return self.pointerMoved(to: point.position) }
            self.pointerDragged(to: point.position)
            args.handled = true
        }
        view.pointerExited.addHandler { [weak self] _, _ in self?.pointerLeft() }
        view.pointerReleased.addHandler { [weak self] _, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.screen) else { return }
            self.pointerReleased(at: point.position)
            _ = try? self.view.releasePointerCapture(args.pointer)
        }
        view.pointerCaptureLost.addHandler { [weak self] _, _ in
            self?.isSelecting = false
            self?.pressedButton = nil
        }
        view.pointerWheelChanged.addHandler { [weak self] _, args in
            guard let self, let args, let point = try? args.getCurrentPoint(self.screen), !TaskKeys.isControlDown,
                  !point.properties.isHorizontalMouseWheel else { return }
            self.wheelTurned(Double(point.properties.mouseWheelDelta), at: point.position)
            args.handled = true
        }
    }

    private var reportsMouse: Bool { terminal.mouseMode != .off && !TaskKeys.isShiftDown }

    private func takesMouse(at place: TerminalSelection.Place) -> Bool {
        reportsMouse && (0..<terminal.rows).contains(place.row - endTop)
    }

    private func cell(at point: WindowsFoundation.Point) -> TerminalSelection.Place? {
        guard let cell else { return nil }
        let column = Int((Double(point.x) / cell.width).rounded(.down)), row = Int((Double(point.y) / cell.height).rounded(.down))
        return .init(row: top + min(max(row, 0), rows.count - 1), column: min(max(column, 0), terminal.cols - 1))
    }

    private func edge(at point: WindowsFoundation.Point) -> TerminalSelection.Place? {
        guard let cell, var place = self.cell(at: point) else { return nil }
        place.column = TerminalSelection.edge(at: Double(point.x) / cell.width,
                                              in: terminal.getScrollInvariantLine(row: place.row), width: terminal.cols)
        return place
    }

    private func line(at row: Int) -> TerminalSelection {
        .line(row, width: terminal.cols) { terminal.getScrollInvariantLine(row: $0) }
    }

    private func report(_ button: Int, release: Bool = false, moved: Bool = false, takesOver: Bool = true,
                        at place: TerminalSelection.Place) {
        let flags = terminal.encodeButton(button: button, release: release, shift: TaskKeys.isShiftDown, meta: TaskKeys.isAltDown,
                                          control: TaskKeys.isControlDown)
        let row = min(max(place.row - endTop, 0), terminal.rows - 1)
        session.point(from: viewer, takesOver: takesOver, releasing: release && !moved ? button : 0) {
            $0.sendEvent(buttonFlags: flags + (moved ? 32 : 0), x: place.column, y: row)
        }
    }

    func pointerPressed(at point: WindowsFoundation.Point, button: Int = 0) {
        guard let place = cell(at: point) else { return }
        if button == 0, TaskKeys.isControlDown, let url = link(at: place) { return openLink(url) }
        if takesMouse(at: place) {
            pressedButton = button
            selection = nil
            setNeedsDraw()
            return report(button, at: place)
        }
        guard button == 0, let edge = edge(at: point) else { return }
        isSelecting = true
        switch clicks.count(x: Double(point.x), y: Double(point.y), within: TerminalPointer.doubleClickTime) {
        case 1 where TaskKeys.isShiftDown && selection != nil && terminal.mouseMode == .off: extendSelection(to: point)
        case 1: selection = TerminalSelection(at: edge)
        case 2: selection = word(at: place)
        default: selection = line(at: place.row)
        }
        setNeedsDraw()
    }

    func pointerDragged(to point: WindowsFoundation.Point) {
        if let pressedButton {
            guard terminal.mouseMode == .buttonEventTracking || terminal.mouseMode == .anyEvent, let place = cell(at: point),
                  points(at: place) else { return }
            return report(pressedButton, moved: true, at: place)
        }
        dragPoint = point
        extendSelection(to: point)
        guard edgeScroll == nil, edgeStep != 0 else { return }
        edgeScroll = Task { [weak self] in
            while let self, self.scrollPastEdge() { try? await Task.sleep(for: Self.edgePause) }
            self?.edgeScroll = nil
        }
    }

    private var edgeStep: Int {
        guard isSelecting, let cell, let dragPoint else { return 0 }
        return TerminalSelection.scrollStep(y: Double(dragPoint.y), height: Double(rows.count) * cell.height,
                                            cell: cell.height, page: rows.count)
    }

    private func scrollPastEdge() -> Bool {
        let step = edgeStep
        guard step != 0, let dragPoint else { return false }
        guard step < 0 ? top > firstRow : top < lastTop else { return true }
        scroll(by: step)
        extendSelection(to: dragPoint)
        return true
    }

    private func extendSelection(to point: WindowsFoundation.Point) {
        guard var next = selection, let edge = edge(at: point), let place = cell(at: point) else { return }
        switch next.unit {
        case .character: next.extend(to: edge)
        case .word: next.extend(over: word(at: place).range)
        case .line: next.extend(over: line(at: place.row).range)
        }
        guard next != selection else { return }
        selection = next
        setNeedsDraw()
    }

    func pointerMoved(to point: WindowsFoundation.Point) {
        if !links.spans.isEmpty { TerminalPointer.showHand() }
        guard !rows.isEmpty, let place = cell(at: point) else { return }
        let isNew = points(at: place), findsLinks = TaskKeys.isControlDown
        guard isNew || findsLinks != self.findsLinks else { return }
        self.findsLinks = findsLinks
        showLink()
        guard isNew, session.isRunning, takesMouse(at: place), terminal.mouseMode.sendMotionEvent() else { return }
        report(0, release: true, moved: true, takesOver: false, at: place)
    }

    private func points(at place: TerminalSelection.Place) -> Bool {
        let next = (row: place.row - top, column: place.column)
        if let pointed, pointed == next { return false }
        pointed = next
        return true
    }

    private func pointerLeft() {
        pointed = nil
        showLink()
    }

    func followLink(_ isOn: Bool) {
        guard isOn != findsLinks else { return }
        findsLinks = isOn
        showLink()
    }

    private func showLink() {
        guard let cell, findsLinks || !links.spans.isEmpty else { return }
        let had = !links.spans.isEmpty
        links.show(linkUnderPointer(), top: top, rows: rows.count, cell: (cell.width, cell.height))
        if pointed != nil, had || !links.spans.isEmpty { TerminalPointer.showHand(!links.spans.isEmpty) }
    }

    private func linkUnderPointer() -> [TerminalLinkSpan] {
        guard findsLinks, let pointed else { return [] }
        let place = TerminalSelection.Place(row: top + pointed.row, column: pointed.column)
        guard let link = linkText(at: place), let url = URL(string: link), canOpenLink(url) else { return [] }
        return TerminalLinkSpan.spans(of: link, at: place, columns: terminal.cols, line: terminal.getScrollInvariantLine(row:),
                                      character: terminal.getCharacter(for:))
    }

    func pointerReleased(at point: WindowsFoundation.Point) {
        if let pressedButton, terminal.mouseMode != .off, let place = cell(at: point) { report(pressedButton, release: true, at: place) }
        pressedButton = nil
        isSelecting = false
        dragPoint = nil
        if selection?.isEmpty == true { selection = nil }
    }

    private func word(at place: TerminalSelection.Place) -> TerminalSelection {
        TerminalSelection.word(at: place, in: terminal.getScrollInvariantLine(row: place.row),
                               character: terminal.getCharacter(for:))
    }

    private func wheelTurned(_ delta: Double, at point: WindowsFoundation.Point) {
        guard let place = cell(at: point) else { return }
        if takesMouse(at: place) {
            let steps = wheel.steps(turning: delta, perNotch: 1)
            for _ in 0..<abs(steps) { report(steps > 0 ? 4 : 5, at: place) }
            return
        }
        guard !terminal.isCurrentBufferAlternate || !TaskKeys.isShiftDown else { return }
        let lines = wheel.steps(turning: delta, perNotch: Self.wheelLines)
        guard lines != 0 else { return }
        if terminal.isCurrentBufferAlternate {
            let key = TerminalKeys.Press(key: lines > 0 ? 0x26 : 0x28)
            guard case let .send(bytes)? = TerminalKeys.action(for: key, hasSelection: false,
                                                               applicationCursor: terminal.applicationCursor) else { return }
            session.type(Array(repeatElement(bytes, count: abs(lines)).joined()), from: viewer)
        } else {
            scroll(by: -lines)
        }
    }

    private func link(at place: TerminalSelection.Place) -> URL? { linkText(at: place).flatMap(URL.init(string:)) }

    private func linkText(at place: TerminalSelection.Place) -> String? {
        terminal.link(at: .buffer(Position(col: place.column, row: place.row - firstRow)), mode: .explicitAndImplicit)
    }
}
