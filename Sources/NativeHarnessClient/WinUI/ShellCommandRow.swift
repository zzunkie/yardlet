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

        @MainActor init(_ message: ClaudeBashMessage, run: ClaudeShellCommandRun?) {
            command = run?.command ?? message.command
            output = run?.output ?? message.output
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
    private let commandBox = Border()
    private let outputText = ConversationStyle.text("", size: ConversationStyle.smallCodeSize, tone: .secondary)
    private let scroller = ScrollViewer()
    private let copyOutput: Button
    private let stopped: StackPanel
    private var links: ConversationLinks
    private let keepEnd: @MainActor (() -> Void) -> Void
    private var message: ClaudeBashMessage
    private var shown: Reading?
    private var generation = 0
    private var isAtEnd = true

    init(_ message: ClaudeBashMessage, entryID: UUID, run: (@MainActor (UUID) -> ClaudeShellCommandRun?)?,
         links: ConversationLinks, keepEnd: @escaping @MainActor (() -> Void) -> Void) {
        self.keepEnd = keepEnd
        self.message = message
        self.entryID = entryID
        self.run = run
        self.links = links
        let copied = CopiedOutput()
        copyOutput = ConversationStyle.copyButton(L10n.string("Copy output")) { copied.text }
        stopped = ConversationStyle.row([
            ConversationStyle.icon(ComposerParts.Glyph.stop, size: 10),
            ConversationStyle.text(L10n.string("Stopped"), size: ConversationStyle.captionSize, tone: .secondary,
                                   selectable: false, wraps: false)
        ], spacing: 5)
        self.copied = copied
        view.spacing = 5
        view.children.append(commandBox)
        view.children.append(makeOutputBox())
        view.children.append(stopped)
        view.loaded.addHandler { [weak self] _, _ in self?.follow() }
        view.onLeavingPage { [weak self] in self?.generation += 1 }
        frame(commandBox)
        commandBox.background = WindowsTheme.subtleFill.brush
        show(Reading(message, run: run?(entryID)))
    }

    func update(_ message: ClaudeBashMessage) {
        guard message != self.message else { return }
        self.message = message
        show(Reading(message, run: run?(entryID)))
    }

    private final class CopiedOutput {
        var text: String?
    }

    private let copied: CopiedOutput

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
            isAtEnd = shown == nil || scroller.scrollableHeight - scroller.verticalOffset < 8
            outputText.text = reading.shown
        }
        outputText.foreground = (reading.tone == .failure ? ConversationStyle.red.solid : WindowsTheme.secondaryText).brush
        copied.text = reading.output.isEmpty ? nil : reading.output
        copyOutput.visibility = reading.output.isEmpty ? .collapsed : .visible
        stopped.visibility = reading.wasStopped ? .visible : .collapsed
        shown = reading
    }

    private func drawCommand(_ command: String) {
        let words = MarkdownView.highlighted(command, language: "bash")
        words.textWrapping = .wrap
        words.verticalAlignment = .center
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 6
        buttons.verticalAlignment = .top
        if let run = links.runInTerminal, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            buttons.children.append(ConversationStyle.runInTerminalButton { run(command) })
        }
        buttons.children.append(ConversationStyle.copyButton(L10n.string("Copy command")) { command })
        commandBox.child = Self.beside(words, buttons)
        try? AutomationProperties.setName(commandBox, L10n.format("Shell command: %@", command))
    }

    private func makeOutputBox() -> Border {
        outputText.fontFamily = ConversationStyle.codeFont()
        outputText.sizeChanged.addHandler { [weak self] _, _ in
            guard let self, self.isAtEnd else { return }
            Task { @MainActor in
                _ = try? self.scroller.changeView(nil, self.scroller.scrollableHeight, nil, true)
            }
        }
        scroller.maxHeight = Self.outputHeight
        scroller.content = outputText
        copyOutput.verticalAlignment = .top
        let box = Border()
        frame(box)
        box.child = Self.beside(scroller, copyOutput)
        try? AutomationProperties.setName(box, L10n.string("Shell command output"))
        return box
    }

    private func frame(_ box: Border) {
        box.cornerRadius = ConversationStyle.corners(8)
        box.borderBrush = WindowsTheme.separator.brush
        box.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        box.padding = Thickness(left: 12, top: 7, right: 8, bottom: 7)
    }

    private static func beside(_ words: FrameworkElement, _ buttons: FrameworkElement) -> Grid {
        let grid = Grid()
        grid.columnSpacing = 8
        SidebarStyle.columns(grid, [SidebarStyle.star, SidebarStyle.auto])
        grid.children.append(words)
        try? Grid.setColumn(buttons, 1)
        grid.children.append(buttons)
        return grid
    }
}
