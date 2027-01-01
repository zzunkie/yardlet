import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class ShellCommandRow {
    struct Reading: Equatable {
        enum Tone { case plain, note, failure }

        var command: String
        var output: String
        var shown: String
        var tone: Tone
        var wasStopped: Bool

        static let mostLinesWhileRunning = 200

        var copies: [(title: String, text: String)] {
            [(L10n.string("Copy command"), command)] + (output.isEmpty ? [] : [(L10n.string("Copy output"), output)])
        }

        @MainActor init(_ message: ClaudeBashMessage, run: ClaudeShellCommandRun?) {
            command = run?.command ?? message.command
            output = run.map { TerminalEscapes.stripped($0.output) } ?? message.output
            wasStopped = run?.state == .stopped
            tone = output.isEmpty ? .note : .plain
            switch run?.state {
            case let .failed(reason):
                shown = reason
                tone = .failure
            case .running:
                shown = output.isEmpty ? L10n.string("Running…") : Self.end(of: output, lines: Self.mostLinesWhileRunning)
            case .finished, .stopped, nil:
                shown = output.isEmpty ? L10n.string("(no output)") : output
            }
        }

        static func end(of text: String, lines: Int) -> String {
            let bytes = text.utf8
            var left = lines, place = bytes.endIndex
            while place > bytes.startIndex {
                let before = bytes.index(before: place)
                if bytes[before] == 10 {
                    left -= 1
                    if left == 0 { return String(text[place...]) }
                }
                place = before
            }
            return text
        }
    }

    let view = StackPanel()

    private static let outputHeight: Double = 160
    private let entryID: UUID
    private let run: (@MainActor (UUID) -> ClaudeShellCommandRun?)?
    private let commandPlace = Border()
    private let outputText = ConversationStyle.text("", size: ConversationStyle.smallCodeSize, tone: .secondary)
    private let scroller = ScrollViewer()
    private let copyOutput: Border
    private let copyCommand: Border
    private let stopped: StackPanel
    private let links: ConversationLinks
    private let keepEnd: @MainActor (() -> Void) -> Void
    private var message: ClaudeBashMessage
    private var shown: Reading?
    private var generation = 0
    private var isAtEnd = true
    private var goesToEnd = false

    init(_ message: ClaudeBashMessage, entryID: UUID, run: (@MainActor (UUID) -> ClaudeShellCommandRun?)?,
         links: ConversationLinks, keepEnd: @escaping @MainActor (() -> Void) -> Void) {
        self.keepEnd = keepEnd
        self.message = message
        self.entryID = entryID
        self.run = run
        self.links = links
        let copied = Copied()
        copyOutput = HoverCopy(title: L10n.string("Copy output")) { copied.output }.button()
        copyCommand = Self.copyCommand { copied.command }.button()
        stopped = ConversationStyle.row([
            ConversationStyle.icon(ComposerParts.Glyph.stop, size: 10),
            ConversationStyle.text(L10n.string("Stopped"), size: ConversationStyle.captionSize, tone: .secondary,
                                   selectable: false, wraps: false)
        ], spacing: 5)
        self.copied = copied
        view.spacing = 5
        view.children.append(commandPlace)
        view.children.append(makeOutputBox())
        view.children.append(stopped)
        view.loaded.addHandler { [weak self] _, _ in self?.follow() }
        view.onLeavingPage { [weak self] in self?.generation += 1 }
        TextMenu.offer(on: outputText) { [weak self] in self?.menuActions ?? [] }
        SidePanelParts.offerMenu(on: view) { [weak self] in self?.menu() }
        show(Reading(message, run: run?(entryID)))
    }

    func update(_ message: ClaudeBashMessage) {
        guard message != self.message else { return }
        self.message = message
        show(Reading(message, run: run?(entryID)))
    }

    private final class Copied {
        var command: String?
        var output: String?
    }

    private let copied: Copied

    private var menuActions: [TextMenu.Action] {
        (shown?.copies ?? []).map { copy in TextMenu.Action(title: copy.title) { _ in ConversationStyle.copy(copy.text) } }
    }

    private func menu() -> MenuFlyout {
        let menu = DesignMenus.menu(of: .conversation)
        for copy in shown?.copies ?? [] {
            menu.items.append(TaskActions.item(copy.title) { ConversationStyle.copy(copy.text) })
        }
        return menu
    }

    private static func copyCommand(_ command: @escaping @MainActor () -> String?) -> HoverCopy {
        HoverCopy(title: L10n.string("Copy command"), glyph: ConversationStyle.Glyph.terminal, payload: command)
    }

    private func follow() {
        generation += 1
        let current = generation
        let reading = withObservationTracking { Reading(message, run: run?(entryID)) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        guard reading != shown else { return }
        keepEnd { show(reading) }
    }

    private func show(_ reading: Reading) {
        guard reading != shown else { return }
        if reading.command != shown?.command { drawCommand(reading.command) }
        if reading.shown != shown?.shown {
            isAtEnd = shown == nil || goesToEnd || scroller.scrollableHeight - scroller.verticalOffset < 8
            outputText.text = reading.shown
        }
        outputText.foreground = (reading.tone == .failure ? ConversationStyle.red.solid : WindowsTheme.secondaryText).brush
        copied.output = reading.output.isEmpty ? nil : reading.output
        copyOutput.visibility = reading.output.isEmpty ? .collapsed : .visible
        stopped.visibility = reading.wasStopped ? .visible : .collapsed
        shown = reading
    }

    private func drawCommand(_ command: String) {
        copied.command = command
        let words = MarkdownView.highlighted(command, language: "bash")
        words.textWrapping = .wrap
        TextMenu.offer(on: words) { [weak self] in self?.menuActions ?? [] }
        let box = Self.box(words, inset: 9)
        box.background = WindowsTheme.subtleFill.brush
        try? AutomationProperties.setName(box, L10n.format("Shell command: %@", command))
        let run = command.allSatisfy(\.isWhitespace) ? nil : links.runInTerminal
        copyCommand.visibility = run == nil ? .collapsed : .visible
        guard let run else {
            commandPlace.child = HoverCopy.over(box, [Self.copyCommand { command }])
            return
        }
        words.margin = Thickness(left: 0, top: 0, right: 22, bottom: 0)
        let button = ConversationWorkLines.markButton(ConversationWorkLines.mark(ConversationStyle.Glyph.terminal),
                                                      title: L10n.string("Run in terminal")) { run(command) }
        button.horizontalAlignment = .right
        button.verticalAlignment = .top
        button.margin = Thickness(left: 0, top: 6, right: 7, bottom: 0)
        let area = Grid()
        area.children.append(box)
        area.children.append(button)
        commandPlace.child = area
    }

    private func makeOutputBox() -> Grid {
        outputText.fontFamily = ConversationStyle.codeFont()
        outputText.sizeChanged.addHandler { [weak self] _, _ in
            guard let self, self.isAtEnd else { return }
            self.goesToEnd = true
            Task { @MainActor in
                _ = try? self.scroller.changeView(nil, self.scroller.scrollableHeight, nil, true)
                try? self.scroller.updateLayout()
                self.goesToEnd = false
            }
        }
        scroller.maxHeight = Self.outputHeight
        scroller.content = outputText
        let box = Self.box(scroller, inset: 6)
        try? AutomationProperties.setName(box, L10n.string("Shell command output"))
        return HoverCopy.over(box, buttons: [copyCommand, copyOutput])
    }

    private static func box(_ content: UIElement, inset: Double) -> Border {
        let box = Border()
        box.cornerRadius = ConversationStyle.corners(8)
        box.borderBrush = WindowsTheme.separator.brush
        box.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        box.padding = Thickness(left: 12, top: inset, right: 12, bottom: inset)
        box.child = content
        return box
    }
}
