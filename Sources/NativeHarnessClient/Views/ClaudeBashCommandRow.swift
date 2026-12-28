import SwiftUI

@MainActor
struct ClaudeShellCommandActions: @MainActor Equatable {
    var isRunning: Bool
    var run: (String) -> Void
    var stop: () -> Void
    var runForEntry: (UUID) -> ClaudeShellCommandRun?
    var task: SessionRecord? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isRunning == rhs.isRunning && lhs.task == rhs.task
    }
}

private struct ClaudeShellCommandActionsKey: EnvironmentKey {
    static let defaultValue: ClaudeShellCommandActions? = nil
}

extension EnvironmentValues {
    var claudeShellCommands: ClaudeShellCommandActions? {
        get { self[ClaudeShellCommandActionsKey.self] }
        set { self[ClaudeShellCommandActionsKey.self] = newValue }
    }
}

struct ClaudeBashCommandRow: View {
    let entryID: UUID
    let message: ClaudeBashMessage
    var runInTerminal: ((String) -> Void)? = nil
    @Environment(\.claudeShellCommands) private var shellCommands
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletCodeFont) private var codeFont
    @Environment(\.colorScheme) private var colorScheme

    static let outputMaximumHeight: CGFloat = 160

    var body: some View {
        let run = shellCommands?.runForEntry(entryID)
        let command = run?.command ?? message.command
        let terminalCommand = ConversationRunInTerminalButton.offer(command, runInTerminal)
        VStack(alignment: .leading, spacing: 5) {
            Text(TranscriptCodeBlock.highlighted(command, language: "bash", isDark: colorScheme == .dark))
                .font(codeFont.font(ofSize: codeFont.size(12.5, scale: interfaceScale))).fontDesign(nil)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
                .padding(.trailing, terminalCommand == nil ? 12 : 34)
                .padding(.vertical, 9)
                .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(ParityTheme.separator) }
                .accessibilityLabel(L10n.format("Shell command: %@", command))
                .hoverCopy(terminalCommand == nil
                           ? [HoverCopyItem(title: L10n.string("Copy command"), systemName: "terminal") { command }] : [])
                .overlay(alignment: .topTrailing) {
                    if let terminalCommand {
                        ConversationRunInTerminalButton(action: terminalCommand)
                            .padding(.top, 5)
                            .padding(.trailing, 6)
                    }
                }
            output(for: run, command: terminalCommand == nil ? nil : command)
            if run?.state == .stopped {
                Label(L10n.string("Stopped"), systemImage: "stop")
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(ConversationDesign.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            Button(L10n.string("Copy command")) { TranscriptClipboard.copy(command) }
            let output = run.map { TerminalEscapes.stripped($0.output) } ?? message.output
            if !output.isEmpty {
                Button(L10n.string("Copy output")) { TranscriptClipboard.copy(output) }
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func output(for run: ClaudeShellCommandRun?, command: String?) -> some View {
        let content = outputContent(for: run)
        let output = run.map { TerminalEscapes.stripped($0.output) } ?? message.output
        let copies = [command.map { command in
            HoverCopyItem(title: L10n.string("Copy command"), systemName: "terminal") { command }
        }, HoverCopyItem(title: L10n.string("Copy output"), systemName: "doc.on.doc") { output }].compactMap { $0 }
        let text = Text(verbatim: content.text)
            .font(codeFont.font(ofSize: codeFont.size(12, scale: interfaceScale))).fontDesign(nil)
            .foregroundStyle(content.isError ? ConversationDesign.failureInk : ParityTheme.text2)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        Group {
            if Self.needsScrolling(content.text) {
                ScrollView(.vertical) { text }
                    .frame(height: Self.outputMaximumHeight * interfaceScale)
                    .defaultScrollAnchor(.bottom)
            } else {
                text
            }
        }
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(ParityTheme.separator) }
        .hoverCopy(output.isEmpty ? Array(copies.dropLast()) : copies)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.string("Shell command output"))
    }

    private func outputContent(for run: ClaudeShellCommandRun?) -> (text: String, isError: Bool) {
        if let run {
            switch run.state {
            case let .failed(message):
                return (message, true)
            case .running:
                let output = TerminalEscapes.stripped(run.output)
                return (output.isEmpty ? L10n.string("Running…") : output, false)
            case .finished, .stopped:
                let output = TerminalEscapes.stripped(run.output)
                return (output.isEmpty ? L10n.string("(no output)") : output, false)
            }
        }
        return (message.output.isEmpty ? L10n.string("(no output)") : message.output, false)
    }

    static func needsScrolling(_ text: String) -> Bool {
        var lines = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            lines += max(1, (line.count + 89) / 90)
            if lines > 9 { return true }
        }
        return false
    }
}
