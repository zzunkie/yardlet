import Foundation
import UWP
import WinUI

struct NoteAskState: Equatable {
    var isAsking = false
    var failure: String?
    var hasSelection = false
    var request = ""
    var canRevise = true

    init(_ asking: NoteBook.Asking = .idle, hasSelection: Bool = false, request: String = "", canRevise: Bool = true) {
        switch asking {
        case .idle: break
        case .asking: isAsking = true
        case let .failed(reason): failure = reason
        }
        self.hasSelection = hasSelection && canRevise
        self.request = request
        self.canRevise = canRevise
    }

    enum Deed: Equatable { case revise, startTask }

    var hasWords: Bool { !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var deed: Deed? { isAsking ? nil : hasSelection ? .revise : hasWords ? .startTask : nil }
    var hint: String { NoteWords.request(isAsking: isAsking, hasSelection: hasSelection) }
    var sendName: String { L10n.string(hasSelection ? "Revise" : "Start a task") }
    var showsAgent: Bool { !hasSelection && !isAsking }
}

@MainActor
final class NoteAskRow {
    let view = StackPanel()
    let field = TextBox()
    var onSend: @MainActor () -> Void = {}
    var onDismiss: @MainActor () -> Void = {}
    var onChange: @MainActor () -> Void = {}
    private let agent = StackPanel()
    private let agentName = ComposerParts.label("", size: Double(DesignTypeMetrics.control), color: WindowsTheme.text)
    private let failure = ConversationStyle.prose("", size: Double(DesignTypeMetrics.caption))
    private let failurePlate: DesignPanel
    private var bar: DesignPanel?
    private let send: Button
    private let waiting = DesignProgressParts.spinner(named: L10n.string("Revising the selection…"))
    private var drawn: NoteAskState?
    private var shownLogo: String?
    private var showsAgent = false

    init() {
        let sent = NoteSent()
        send = DesignParts.iconButton(ComposerParts.Glyph.arrowUp, name: L10n.string("Start a task"), isProminent: true,
                                      side: 30) { sent.action() }
        let dismissed = NoteSent()
        let dismiss = DesignParts.iconButton("\u{E711}", name: L10n.string("Dismiss"), side: 24) { dismissed.action() }
        failure.foreground = WindowsTheme.bad.brush
        failure.verticalAlignment = .center
        failurePlate = DesignPanel(.surface, ConnectorSetupParts.ending(failure, [dismiss]), radius: 16)
        failurePlate.padding = DesignParts.sides(14, 8)
        sent.action = { [weak self] in self?.onSend() }
        dismissed.action = { [weak self] in
            guard let self else { return }
            KeptKeyboard.handOn(from: self.failurePlate.view, to: self.field)
            self.onDismiss()
        }
        layOut()
        field.textChanged.addHandler { [weak self] _, _ in self?.onChange() }
        field.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .enter, !args.keyStatus.wasKeyDown else { return }
            args.handled = true
            self.onSend()
        }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fitAgent() }
        show(NoteAskState(), agent: nil)
    }

    var request: String {
        get { field.text }
        set { if field.text != newValue { field.text = newValue } }
    }

    private func layOut() {
        ComposerParts.styleBare(field)
        field.fontSize = Double(DesignTypeMetrics.body)
        field.minHeight = 0
        field.verticalAlignment = .center
        field.selectionHighlightColor = WindowsTheme.selection.brush
        DroppedWords.take(on: field)
        agent.orientation = .horizontal
        agent.spacing = 6
        agent.verticalAlignment = .center
        let end = Grid()
        end.verticalAlignment = .center
        waiting.width = 30
        waiting.horizontalAlignment = .center
        end.children.append(send)
        end.children.append(waiting)
        let row = Grid()
        row.columnSpacing = 8
        row.verticalAlignment = .center
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        for (column, part) in ([field, agent, end] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(part, Int32(column))
            row.children.append(part)
        }
        let panel = DesignPanel(.control, row)
        panel.padding = DesignParts.sides(18, 0, 10)
        panel.view.minHeight = NotesLook.barHeight
        view.spacing = 8
        view.maxWidth = NotesLook.barWidth + 2 * NotesLook.barSide
        view.padding = DesignParts.sides(NotesLook.barSide, 8, nil, NotesLook.barSide)
        view.children.append(failurePlate.view)
        view.children.append(panel.view)
        bar = panel
    }

    private func fitAgent() {
        let isWide = view.actualWidth == 0 || view.actualWidth >= TextScale.shared.value.width(NotesLook.agentRoom, holding: 13)
        ConnectorSetupParts.show(agent, when: showsAgent && isWide)
    }

    func show(_ state: NoteAskState, agent chosen: (harness: HarnessKind, name: String)?) {
        let logoName = chosen.map(\.harness.rawValue)
        if logoName != shownLogo {
            shownLogo = logoName
            agent.children.clear()
            if let logo = chosen.flatMap({ HarnessIcon.element(for: $0.harness) }) { agent.children.append(logo) }
            agent.children.append(agentName)
        }
        if let name = chosen?.name, agentName.text != name { agentName.text = name }
        showsAgent = chosen != nil && state.showsAgent
        fitAgent()
        let last = drawn
        guard state != last else { return }
        drawn = state
        if field.placeholderText != state.hint {
            field.placeholderText = state.hint
            try? AutomationProperties.setName(field, state.hint)
        }
        field.isReadOnly = state.isAsking
        if state.isAsking { KeptKeyboard.handOn(from: send, to: field) }
        ConnectorSetupParts.show(send, when: !state.isAsking)
        ConnectorSetupParts.show(waiting, when: state.isAsking)
        ConnectorSetupParts.enable(send, state.deed != nil)
        if state.sendName != last?.sendName {
            try? AutomationProperties.setName(send, state.sendName)
            HoverHint.show(state.sendName, on: send)
        }
        if state.failure == nil { KeptKeyboard.handOn(from: failurePlate.view, to: field) }
        ConnectorSetupParts.show(failurePlate.view, when: state.failure != nil)
        ConnectorSetupParts.show(state.failure, in: failure)
        if let words = state.failure, words != last?.failure { ScreenReader.say(words, from: field) }
        if state.isAsking, last?.isAsking != true { ScreenReader.say(state.hint, from: field) }
    }
}

@MainActor
private final class NoteSent {
    var action: @MainActor () -> Void = {}
}
