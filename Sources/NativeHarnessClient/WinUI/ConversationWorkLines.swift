import Foundation
import UWP
import WinUI

@MainActor
struct ConversationLineContext {
    let harness: HarnessKind
    let workspaceURL: URL?
    let choices: ConversationDisclosureChoices
    let links: ConversationLinks
    let connectorViews: ConnectorViewHost?
    var agents: ConversationAgentActions?
    var loadDetail: (@MainActor (String) -> Void)?
    var output: CommandOutputBox?
    var made: ConversationWorkFold.MadeToggle?
    var isLiveThought = false
    var texts: FindableTexts?
}

@MainActor
enum ConversationWorkLines {

    static func statusLine(words: [ConversationLineWords], phase: ConversationItemPhase, name: String,
                           size: Double = ConversationStyle.statusLineSize,
                           startsOpen: Bool, marksFailure: Bool = false,
                           trailing: [UIElement] = [], actions: [UIElement] = [],
                           pictures: [ConversationPicture] = [],
                           detail: (@MainActor () -> UIElement)?, made: ConversationWorkFold.MadeToggle? = nil,
                           texts: FindableTexts? = nil, onToggle: (@MainActor (Bool) -> Void)? = nil) -> UIElement {
        let lines = words.isEmpty ? [ConversationLineWords(verb: name)] : words
        let isOpen = startsOpen && detail != nil
        let caret = detail.map { _ in ConversationStyle.caret(isOpen: isOpen) }
        let trailing = marksFailure ? [failed()] + trailing : trailing
        let (labels, subjects) = labels(lines, phase: phase, size: size, trailing: trailing, caret: caret, texts: texts)
        let header = Grid()
        for width in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto)] {
            let column = ColumnDefinition()
            column.width = width
            header.columnDefinitions.append(column)
        }
        let panel = StackPanel()
        panel.spacing = 4
        ScreenReader.gather(panel)
        panel.children.append(header)
        let accessibleName = ConversationLineWording.spoken(lines, marksFailure: marksFailure)
        let thumbnails = ConversationImages.thumbnails(pictures)
        if let detail {
            let detailPanel = StackPanel()
            detailPanel.margin = Thickness(left: 4, top: 0, right: 0, bottom: 4)
            let drawn = DrawnOnce()
            let show = { (open: Bool) in
                caret?.glyph = open ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronRight
                for subject in subjects { subject.foreground = ConversationStyle.brush(open ? .primary : .secondary) }
                if open, !drawn.isDrawn {
                    drawn.isDrawn = true
                    detailPanel.children.append(detail())
                }
                detailPanel.visibility = open ? .visible : .collapsed
                thumbnails?.visibility = open ? .collapsed : .visible
            }
            let toggle = ConversationStyle.disclosure(labels, name: accessibleName, isOpen: isOpen) { open in
                show(open)
                onToggle?(open)
            }
            if size < ConversationStyle.statusLineSize { toggle.margin = Thickness(left: 0, top: -4, right: 0, bottom: -4) }
            describe(toggle, as: name, saying: accessibleName)
            header.children.append(toggle)
            made?.toggle = toggle
            show(isOpen)
            panel.children.append(detailPanel)
        } else {
            labels.margin = Thickness(left: 2, top: 0, right: 2, bottom: 0)
            try? AutomationProperties.setName(labels, accessibleName)
            describe(labels, as: name, saying: accessibleName)
            header.children.append(labels)
        }
        var end: [UIElement] = actions
        if let thumbnails {
            thumbnails.margin = Thickness(left: 6, top: 0, right: actions.isEmpty ? 0 : 4, bottom: 0)
            end.insert(thumbnails, at: 0)
        }
        let actionRow = ConversationStyle.row(end, spacing: 2)
        actionRow.verticalAlignment = .top
        try? Grid.setColumn(actionRow, 1)
        header.children.append(actionRow)
        return panel
    }

    private static func describe(_ line: FrameworkElement, as name: String, saying words: String) {
        guard name != words else { return }
        try? AutomationProperties.setHelpText(line, name)
    }

    private static func labels(_ lines: [ConversationLineWords], phase: ConversationItemPhase, size: Double,
                               trailing: [UIElement], caret: FontIcon?,
                               texts: FindableTexts?) -> (view: StackPanel, subjects: [MiddleLabel]) {
        var subjects: [MiddleLabel] = []
        let labels = StackPanel()
        for (index, line) in lines.enumerated() {
            var pieces: [(element: UIElement, shrinks: Bool)] = [], names: [MiddleLabel] = [], verbs: [TextBlock] = []
            for (part, isSubject) in [(line.leading, true), (line.verb, false), (line.trailing, true)] where !part.isEmpty {
                let tone: ConversationStyle.Tone = phase == .running ? .secondary : .tertiary
                if isSubject {
                    let piece = MiddleLabel(part, size: size, weight: 400, offersWhole: false)
                    names.append(piece)
                    pieces.append((piece.view, true))
                } else {
                    let piece = ConversationStyle.text(part, size: size, tone: tone, selectable: false, wraps: false)
                    piece.verticalAlignment = .center
                    pieces.append((piece, false))
                    verbs.append(piece)
                }
            }
            if index == 0 {
                pieces += trailing.map { (element: $0, shrinks: false) }
                if let caret { pieces.append((caret, false)) }
            }
            let row = wordsRow(pieces)
            row.minHeight = ConversationStyle.statusLineHeight
            labels.children.append(row)
            subjects += names
            texts?.add(line: row, at: .block([index]), showing: line.text) { verbs + names.flatMap(\.texts) }
        }
        return (labels, subjects)
    }

    static func wordsRow(_ pieces: [(element: UIElement, shrinks: Bool)], spacing: Double = 6) -> Grid {
        let row = Grid()
        row.horizontalAlignment = .left
        row.columnSpacing = spacing
        for (index, piece) in pieces.enumerated() {
            let column = ColumnDefinition()
            column.width = piece.shrinks ? GridLength(value: 1, gridUnitType: .star)
                : GridLength(value: 0, gridUnitType: .auto)
            row.columnDefinitions.append(column)
            if let placed = piece.element as? FrameworkElement { try? Grid.setColumn(placed, Int32(index)) }
            row.children.append(piece.element)
        }
        return row
    }

    private final class DrawnOnce {
        var isDrawn = false
    }

    struct GroupFace: Equatable {
        let title: ConversationLineWords
        let phase: ConversationItemPhase
        let pictures: [ConversationPicture]

        @MainActor
        init(_ items: [ConversationItem], context: ConversationLineContext) {
            title = ConversationWorkSummary.header(for: items, harness: context.harness)
            phase = ConversationWorkSummary.phase(of: items)
            pictures = items.flatMap { $0.toolPictures(in: context.links.workspace) }
        }
    }

    static func groupHead(_ face: GroupFace, texts: FindableTexts) -> ConversationWorkFold.Head {
        let spinner = face.phase == .running ? DesignProgressParts.working(ConversationStyle.look.isDesign) : nil
        let caret = ConversationStyle.caret(isOpen: false)
        let (labels, subjects) = labels([face.title], phase: face.phase, size: ConversationStyle.statusLineSize,
                                        trailing: [spinner].compactMap(\.self), caret: caret, texts: texts)
        let thumbnails = ConversationImages.thumbnails(face.pictures)
        thumbnails?.margin = Thickness(left: 6, top: 0, right: 0, bottom: 0)
        return .init(label: labels, name: face.title.text, beside: thumbnails, texts: texts) { open in
            spinner?.visibility = open ? .collapsed : .visible
            caret.glyph = open ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronRight
            for subject in subjects { subject.foreground = ConversationStyle.brush(open ? .primary : .secondary) }
            thumbnails?.visibility = open ? .collapsed : .visible
        }
    }

    struct LiveFace: Equatable {
        let activity: ConversationLiveWork.Activity
        let opens: Bool
        let pictures: [ConversationPicture]

        @MainActor
        init(_ live: ConversationLiveWork, context: ConversationLineContext) {
            activity = live.activity
            opens = !live.items.isEmpty
            pictures = live.items.flatMap { $0.toolPictures(in: context.links.workspace) }
        }
    }

    static func liveHead(_ face: LiveFace, detail: TextBlock,
                         shimmer: @MainActor (TextBlock) -> Void) -> ConversationWorkFold.Head {
        let activity = ConversationStyle.text(face.activity.text, size: ConversationStyle.statusLineSize,
                                              tone: face.activity.isWaitingOnPerson ? .primary : .secondary,
                                              selectable: false, wraps: false)
        if face.activity.isProviderWorking { shimmer(activity) }
        activity.verticalAlignment = .center
        detail.fontSize = ConversationStyle.statusLineSize
        detail.foreground = WindowsTheme.tertiaryText.brush
        detail.verticalAlignment = .center
        detail.isTextSelectionEnabled = false
        ConversationStyle.steadyDigits(detail)
        var pieces: [UIElement] = [liveMark(face.activity.mark), activity, detail]
        let caret = ConversationStyle.caret(isOpen: false)
        if face.opens { pieces.append(caret) }
        let thumbnails = ConversationImages.thumbnails(face.pictures)
        thumbnails?.margin = Thickness(left: 4, top: 0, right: 0, bottom: 0)
        let label = ConversationStyle.row(pieces, shortening: 1)
        label.minHeight = ConversationStyle.statusLineHeight
        return .init(label: label, name: face.activity.text, beside: thumbnails) { open in
            caret.glyph = open ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronRight
            thumbnails?.visibility = open ? .collapsed : .visible
        }
    }

    private static func liveMark(_ mark: ConversationLiveWork.Mark) -> UIElement {
        let element: FrameworkElement
        switch mark {
        case .thinking:
            element = ConversationStyle.icon(ConversationStyle.Glyph.lightbulb, size: 12)
        case .working:
            element = DesignProgressParts.working(ConversationStyle.look.isDesign)
        case .waitingOnPerson:
            let hand = TextBlock()
            hand.text = "\u{270B}"
            hand.fontFamily = FontFamily("Segoe UI Symbol")
            hand.isColorFontEnabled = false
            hand.fontSize = 12
            hand.foreground = (ConversationStyle.look.isDesign ? WindowsTheme.accentText : ConversationStyle.orange.solid).brush
            hand.verticalAlignment = .center
            let room = SidebarStyle.words(14, size: 12).value
            hand.maxWidth = room
            hand.maxHeight = room
            element = hand
        case .reconnecting:
            element = ConversationStyle.icon(ConversationStyle.Glyph.sync, size: 12)
        }
        let frame = Border()
        SidebarStyle.leastSquare(14, of: frame)
        element.horizontalAlignment = .center
        frame.child = element
        return frame
    }

    static func line(for item: ConversationItem, context: ConversationLineContext) -> UIElement? {
        let startsOpen = ConversationWorkDisclosure.lineStartsOpen(item, choice: context.choices.choice(item.id),
                                                                   isLiveThought: context.isLiveThought)
        let choices = context.choices
        let record: @MainActor (Bool) -> Void = { open in choices.record(item.id, isOpen: open) }
        let output = context.output ?? CommandOutputBox(item)
        let actions = !item.hasCopyDetails ? [] : copyDetails { output.details }
        switch item.kind {
        case let .command(command):
            let controls = CommandLineControls.make(item, command, context: context)
            let line = commandLine(item, command, output: output, context: context, startsOpen: startsOpen,
                                   actions: (controls?.buttons ?? []) + runInTerminal(command, context) + actions, record: record)
            return controls?.under(line) ?? line
        case let .fileChange(change):
            return fileChangeLine(item, change, context: context, startsOpen: startsOpen, actions: actions, record: record)
        case let .tool(tool):
            return toolLine(item, tool, context: context, startsOpen: startsOpen, actions: actions, record: record)
        case let .reasoning(summary, detail, isStreaming) where ConversationWorkGrouping.showsThought(item):
            let texts = [summary, detail].compactMap { $0 }.filter { !$0.isEmpty }
            let isDesign = ConversationStyle.look.isDesign
            let title = ConversationLineWording.thoughtTitle(isStreaming: isStreaming, newDesign: isDesign)
            var thought: (@MainActor () -> UIElement)?
            if !texts.isEmpty {
                thought = {
                    let stack = StackPanel()
                    stack.spacing = 6
                    for text in texts {
                        let block = ConversationStyle.prose(text, size: ConversationStyle.captionSize, tone: .secondary)
                        block.lineHeight = ConversationStyle.proseLineHeight(ConversationStyle.captionSize)
                        stack.children.append(block)
                    }
                    return stack
                }
            }
            return statusLine(words: [ConversationLineWords(verb: title)], phase: isStreaming ? .running : .completed,
                              name: ConversationLineWording.thoughtTitle(isStreaming: false, newDesign: isDesign), startsOpen: startsOpen, actions: actions,
                              detail: thought, made: context.made, texts: context.texts, onToggle: record)
        default:
            return nil
        }
    }

    private static func commandLine(_ item: ConversationItem, _ command: ConversationCommand, output: CommandOutputBox,
                                    context: ConversationLineContext, startsOpen: Bool, actions: [UIElement],
                                    record: @escaping @MainActor (Bool) -> Void) -> UIElement {
        let commandOutput = command.output ?? ""
        let words = ConversationLineWording.command(command, phase: item.phase, harness: context.harness)
        let showsCommand = !ConversationLineWording.showsWholeCommand(command, words: words)
            && !command.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let failedExit = command.exitCode.map { $0 != 0 } ?? false
        var trailing: [UIElement] = []
        if item.phase == .running { trailing.append(DesignProgressParts.working(ConversationStyle.look.isDesign)) }
        if command.isApproved { trailing.append(allowedMark()) }
        var detail: (@MainActor () -> UIElement)?
        if !commandOutput.isEmpty || showsCommand || failedExit {
            detail = {
                let stack = StackPanel()
                stack.spacing = 6
                if showsCommand {
                    let text = ConversationStyle.text(command.command, size: ConversationStyle.smallCodeSize)
                    text.fontFamily = ConversationStyle.codeFont()
                    text.margin = Thickness(left: 0, top: 0, right: 28, bottom: 0)
                    stack.children.append(HoverCopy.over(text, [HoverCopy(title: L10n.string("Copy command")) { command.command }],
                                                         top: -4))
                }
                if !commandOutput.isEmpty { stack.children.append(output.makeView(copying: showsCommand ? nil : command.command)) }
                if let exitCode = command.exitCode, exitCode != 0 {
                    let exit = ConversationStyle.prose(HarnessAdapterError.exitWords(exitCode),
                                                       size: ConversationStyle.captionSize)
                    exit.foreground = ConversationStyle.red.solid.brush
                    ConversationStyle.steadyDigits(exit)
                    stack.children.append(exit)
                }
                return stack
            }
        }
        return statusLine(words: words, phase: item.phase, name: L10n.string("Command"), startsOpen: startsOpen,
                          marksFailure: ConversationLineWording.marksFailure(item, harness: context.harness),
                          trailing: trailing, actions: actions, detail: detail, made: context.made, texts: context.texts,
                          onToggle: record)
    }

    private static func fileChangeLine(_ item: ConversationItem, _ change: ConversationFileChange,
                                       context: ConversationLineContext, startsOpen: Bool, actions: [UIElement],
                                       record: @escaping @MainActor (Bool) -> Void) -> UIElement {
        let rows = change.placesRowsInWorkspace ? change.rows.map { $0.placed(in: context.workspaceURL) } : change.rows
        let error = change.errorMessage.flatMap { $0.isEmpty ? nil : $0 }
        var trailing: [UIElement] = []
        if rows.count == 1, let counts = rows[0].lineCounts { trailing.append(FileChangeView.counts(counts, size: 13)) }
        if change.isApproved { trailing.append(allowedMark()) }
        let shown = rows.filter(\.canExpand)
        var detail: (@MainActor () -> UIElement)?
        if !shown.isEmpty || error != nil {
            detail = {
                let stack = StackPanel()
                stack.spacing = 6
                FileChangeView.put(shown, in: stack) { row in
                    let handoff = change.handoffs.first { $0.relativePath == row.id }
                    return FileChangeView.diffBox(row, title: row.displayPath, handoff: handoff, links: context.links)
                }
                if let error { stack.children.append(errorText(error)) }
                return stack
            }
        }
        let names = rows.map(\.fileName).joined(separator: ", ")
        return statusLine(words: [ConversationLineWords(verb: rows.first?.verb ?? L10n.string("Edited"), trailing: names)],
                          phase: item.phase,
                          name: shown.isEmpty ? L10n.string("File change") : L10n.format("Toggle diff for %@", names),
                          startsOpen: startsOpen,
                          marksFailure: ConversationLineWording.marksFailure(item, harness: context.harness),
                          trailing: trailing, actions: actions, detail: detail, made: context.made, texts: context.texts,
                          onToggle: record)
    }

    private static func toolLine(_ item: ConversationItem, _ tool: ConversationTool, context: ConversationLineContext,
                                 startsOpen: Bool, actions: [UIElement],
                                 record: @escaping @MainActor (Bool) -> Void) -> UIElement {
        let texts = [tool.input, tool.output, tool.detail, tool.errorMessage].compactMap { $0 }.filter { !$0.isEmpty }
        let mcpBlocks = tool.mcpResult?.blocks ?? []
        let pictures = tool.pictures(in: context.links.workspace)
        var trailing: [UIElement] = []
        if let connector = tool.connector {
            trailing.append(ConnectorIcon.element(connector.connector, presetID: connector.presetID, sources: connector.icons, size: 16))
        }
        if let counts = tool.lineCounts { trailing.append(FileChangeView.counts(counts, size: 13)) }
        if item.phase == .running { trailing.append(DesignProgressParts.working(ConversationStyle.look.isDesign)) }
        if tool.isApproved { trailing.append(allowedMark()) }
        let loadDetail = tool.loadsDetailOnOpen ? context.loadDetail : nil
        let isLoading = loadDetail != nil && tool.output == nil && tool.diff == nil && tool.diffs.isEmpty
        let hasDetail = !texts.isEmpty || !mcpBlocks.isEmpty || tool.diff != nil || !tool.diffs.isEmpty
            || !tool.images.isEmpty || loadDetail != nil
        let words = tool.kind.wordedLines
            ?? [ConversationLineWording.tool(tool, phase: item.phase, harness: context.harness,
                                             workspaceURL: context.workspaceURL)]
        let workspaceURL = context.workspaceURL
        var detail: (@MainActor () -> UIElement)?
        if hasDetail {
            detail = {
                let stack = StackPanel()
                stack.spacing = 10
                if let input = tool.input, !input.isEmpty { stack.children.append(section(L10n.string("Input"), input)) }
                if let output = tool.output, !output.isEmpty {
                    stack.children.append(section(L10n.string("Output"), output))
                }
                if let detail = tool.detail, !detail.isEmpty { stack.children.append(outputBox(detail)) }
                if let error = tool.errorMessage, !error.isEmpty { stack.children.append(errorText(error)) }
                if let own = ConversationImages.details(Array(pictures.prefix(tool.images.count))) {
                    stack.children.append(own)
                }
                let resultPictures = Array(pictures.dropFirst(tool.images.count))
                for block in mcpBlocks {
                    switch block {
                    case let .text(_, text):
                        stack.children.append(outputBox(text))
                    case let .image(id, data, _):
                        let key = CodexMCPResultProjection.previewKey(block: id, data: data)
                        if let index = resultPictures.firstIndex(where: { $0.key == key }) {
                            stack.children.append(ConversationImages.tile(at: index, of: resultPictures))
                        }
                    case let .resourceLink(_, link):
                        stack.children.append(ToolResourceLink.view(link, links: context.links))
                    }
                }
                if let diff = tool.diff {
                    let row = ConversationFileChangeProjection.row(for: diff, phase: item.phase, workspaceURL: workspaceURL)
                    if row.canExpand {
                        stack.children.append(FileChangeView.diffBox(row, title: row.displayPath, links: context.links))
                    }
                }
                let diffs = tool.diffs.map { diff in
                    (path: diff.path, row: ConversationFileChangeProjection.row(for: diff, phase: item.phase, workspaceURL: nil))
                }.filter(\.row.canExpand)
                FileChangeView.put(diffs.map(\.row), in: stack) { row in
                    let title = diffs.first { $0.row.id == row.id }?.path ?? row.displayPath
                    return FileChangeView.diffBox(row, title: title, links: context.links)
                }
                if isLoading {
                    loadDetail?(item.id)
                    stack.children.append(loadingMark())
                }
                return stack
            }
        }
        if tool.drawsView { detail = viewDetail(item, tool, context: context, otherwise: detail) }
        return statusLine(words: words, phase: item.phase, name: ConversationLineWording.toolAccessibilityLabel(tool),
                          startsOpen: startsOpen,
                          marksFailure: ConversationLineWording.marksFailure(item, harness: context.harness),
                          trailing: trailing, actions: actions, pictures: pictures,
                          detail: detail, made: context.made, texts: context.texts) { open in
            record(open)
            if open { loadDetail?(item.id) }
        }
    }

    private static func loadingMark() -> UIElement {
        let mark = ConversationStyle.spinner()
        mark.horizontalAlignment = .left
        try? AutomationProperties.setName(mark, L10n.string("Loading"))
        return mark
    }

    private static func viewDetail(_ item: ConversationItem, _ tool: ConversationTool, context: ConversationLineContext,
                                   otherwise detail: (@MainActor () -> UIElement)?) -> (@MainActor () -> UIElement)? {
        let links = context.links
        if let widget = tool.widget { return { EmbeddedPageBlock.widget(widget, id: item.id, links: links) } }
        guard let view = tool.view, let host = context.connectorViews, host.result(for: view) != nil else { return detail }
        return { EmbeddedPageBlock.connector(view, host: host, links: links) { detail?() ?? StackPanel() } }
    }

    static let outputHeight: Double = 280

    static func outputBox(_ text: String) -> UIElement { outputFrame(outputScroller(text)) }

    private static func outputScroller(_ text: String) -> ScrollViewer {
        let pieces = OutputPieces()
        pieces.show(TerminalEscapes.stripped(text))
        let scroller = pieces.makeView()
        scroller.maxHeight = outputHeight
        return scroller
    }

    static func outputWords(_ text: String) -> TextBlock {
        let block = ConversationStyle.text(text, size: ConversationStyle.smallCodeSize, tone: .secondary)
        block.fontFamily = ConversationStyle.codeFont()
        return block
    }

    static func outputFrame(_ content: UIElement) -> Border {
        let frame = Border()
        frame.background = WindowsTheme.subtleFill.brush
        frame.cornerRadius = ConversationStyle.corners(6)
        frame.padding = Thickness(left: 8, top: 8, right: 8, bottom: 8)
        frame.child = content
        return frame
    }

    static func section(_ title: String, _ text: String) -> UIElement {
        let stack = StackPanel()
        stack.spacing = 5
        stack.children.append(ConversationStyle.prose(title, size: ConversationStyle.captionSize, tone: .tertiary,
                                                      semibold: true))
        stack.children.append(outputScroller(text))
        return stack
    }

    static func errorText(_ text: String) -> TextBlock {
        let block = ConversationStyle.prose(TerminalEscapes.stripped(text), size: ConversationStyle.captionSize)
        block.foreground = ConversationStyle.red.solid.brush
        return block
    }

    private static func failed() -> TextBlock {
        let block = ConversationStyle.text(L10n.string("Failed"), size: ConversationStyle.statusLineSize,
                                           selectable: false, wraps: false)
        block.foreground = ConversationStyle.red.solid.brush
        block.verticalAlignment = .center
        return block
    }

    static func allowedMark() -> UIElement {
        let words = ConversationStyle.text(L10n.string("Allowed"), size: ConversationStyle.captionSize, tone: .secondary,
                                           selectable: false, wraps: false)
        words.verticalAlignment = .center
        let mark = ConversationStyle.row([
            ConversationStyle.icon(ConversationStyle.Glyph.shield, size: 11, brush: ConversationStyle.green.solid.brush), words
        ], spacing: 3)
        mark.verticalAlignment = .center
        return mark
    }

    private static func runInTerminal(_ command: ConversationCommand, _ context: ConversationLineContext) -> [UIElement] {
        guard let run = context.links.run(AgentCommandInTerminal(command)) else { return [] }
        return [markButton(mark(ConversationStyle.Glyph.terminal), title: L10n.string("Run in terminal"), action: run)]
    }

    static func copyDetails(of item: ConversationItem) -> [UIElement] {
        item.hasCopyDetails ? copyDetails { item.copyDetails.map(TerminalEscapes.stripped) } : []
    }

    private static func copyDetails(_ details: @escaping @MainActor () -> String?) -> [UIElement] {
        [copyButton(mark(ConversationStyle.Glyph.copy), title: L10n.string("Copy item details"), payload: details)]
    }

    static func copyButton(_ mark: FontIcon, title: String, payload: @escaping @MainActor () -> String?) -> Button {
        let feedback = CopyFeedback(title, mark: mark)
        let button = markButton(mark, title: title) {}
        button.click.addHandler { sender, _ in
            if let text = payload() { feedback.show(ConversationStyle.copy(text, tells: false), on: sender as? Button) }
        }
        return button
    }

    static func mark(_ glyph: String) -> FontIcon {
        let mark = ConversationStyle.icon(glyph, size: 11, brush: WindowsTheme.tertiaryText.brush)
        mark.horizontalAlignment = .center
        return mark
    }

    static func markButton(_ mark: FontIcon, title: String, action: @escaping @MainActor () -> Void) -> Button {
        let frame = Border()
        frame.width = 22
        frame.height = 22
        frame.child = mark
        let button = ConversationStyle.plainButton(frame, name: title, action: action)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        try? ToolTipService.setToolTip(button, title)
        return button
    }
}
