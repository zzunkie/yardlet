import Foundation
import Observation
import UWP
import WinUI

@MainActor
struct ConversationAgentActions {
    var openThread: (@MainActor (String) -> Void)?
    var openSubtask: (@MainActor (HarnessActivity) -> Void)?
    var stopSubtask: (@MainActor (HarnessActivity) -> Void)?
    var runInBackground: (@MainActor (HarnessActivity) -> Void)?
    var controlsSubtasks: @MainActor () -> Bool = { false }
    var state: @MainActor () -> HarnessActivityControlState = { HarnessActivityControlState() }
    var run: @MainActor (_ agentID: String?, _ prompt: String) -> AgentRun? = { _, _ in nil }
    var openRun: (@MainActor (_ id: UUID, _ name: String) -> Void)?
    var stopRun: @MainActor (AgentRun) -> Void = { _ in }
    var modelNames: @MainActor () -> HarnessModelNames? = { nil }
}

@MainActor
final class ConversationAgentCard {
    let view = Border()

    private enum Action: Equatable {
        case openThread(String)
        case openSubtask(HarnessActivity)
        case runInBackground(HarnessActivity)
        case stopSubtask(HarnessActivity)
        case openRun(UUID, name: String)
        case stopRun
    }

    private struct Control: Equatable {
        let route: Int
        let action: Action
        let title: String
        let glyph: String
        var isEnabled = true

        var kind: String {
            switch action {
            case .openThread, .openSubtask, .openRun: "open"
            case .runInBackground: "background"
            case .stopSubtask, .stopRun: "stop"
            }
        }
    }

    private struct Controls: Equatable {
        var buttons: [Control] = []
        var progress: String?
        var needsApproval = false
        var errors: [String] = []
        var model: String?
    }

    private static let pause = Duration.milliseconds(500)
    private static let progressWidth: Double = 360
    private static let leastTitle: Double = 84
    private static let wordSpacing: Double = 7
    private let id: String
    private let choices: ConversationDisclosureChoices
    private let stack = StackPanel()
    private let head = Border()
    private let details = StackPanel()
    private let progress: TextBlock
    private var model = TextBlock()
    private var headRoom = Grid()
    private var headExtras: [UIElement] = []
    private var toggle: ToggleButton?
    private let foot = WrappingRow(spacing: 12)
    private let errors = StackPanel()
    private var item: ConversationItem
    private var subagent: ConversationSubagent
    private var actions: ConversationAgentActions?
    private var controls = Controls()
    private var generation = 0

    init(_ item: ConversationItem, _ subagent: ConversationSubagent, actions: ConversationAgentActions?,
         choices: ConversationDisclosureChoices) {
        id = item.id
        self.item = item
        self.subagent = subagent
        self.actions = actions
        self.choices = choices
        progress = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .secondary, selectable: false,
                                          wraps: false)
        progress.verticalAlignment = .center
        view.background = WindowsTheme.elevated.brush
        view.borderBrush = WindowsTheme.separator.brush
        view.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        view.cornerRadius = ConversationStyle.corners(ConversationStyle.cardCornerRadius)
        view.padding = Thickness(left: 9, top: 7, right: 9, bottom: 7)
        view.child = stack
        stack.spacing = 8
        details.spacing = 10
        errors.spacing = 4
        KeyboardRest.prepare(view)
        for part in [head, details, foot.view, errors] as [FrameworkElement] { stack.children.append(part) }
        draw()
        follow()
    }

    func update(_ item: ConversationItem, _ subagent: ConversationSubagent, actions: ConversationAgentActions?) {
        let isSame = item == self.item
        self.item = item
        self.subagent = subagent
        self.actions = actions
        if !isSame { draw() }
        follow()
    }

    private var isOpen: Bool { hasDetails && (choices.choice(id) ?? (item.phase == .failed)) }

    private var hasDetails: Bool {
        [subagent.detail, subagent.input, subagent.output].contains { $0?.isEmpty == false }
    }

    private func draw() {
        let hadKeyboard = toggle?.focusState == .keyboard
        toggle = nil
        let caret = ConversationStyle.caret(isOpen: isOpen)
        let label = header(caret: hasDetails ? caret : nil)
        let line = Grid()
        line.columnSpacing = 6
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        if hasDetails {
            let toggle = ConversationStyle.disclosure(label, name: subagent.title, isOpen: isOpen) { [weak self] open in
                guard let self else { return }
                self.choices.record(self.id, isOpen: open)
                caret.glyph = open ? ConversationStyle.Glyph.chevronDown : ConversationStyle.Glyph.chevronRight
                self.drawDetails()
            }
            toggle.horizontalAlignment = .stretch
            toggle.horizontalContentAlignment = .stretch
            try? AutomationProperties.setItemStatus(toggle, status)
            line.children.append(toggle)
            self.toggle = toggle
        } else {
            line.children.append(label)
        }
        let copy = ConversationStyle.row(ConversationWorkLines.copyDetails(of: item), spacing: 0)
        copy.verticalAlignment = .center
        try? Grid.setColumn(copy, 1)
        line.children.append(copy)
        head.child = line
        if hadKeyboard, let toggle {
            try? head.updateLayout()
            WindowKeyboard.give(.keyboard, to: toggle)
        }
        try? AutomationProperties.setName(view, "\(subagent.title), \(status)")
        drawDetails()
    }

    private var status: String {
        switch item.phase {
        case .running: L10n.string("In progress")
        case .completed: L10n.string("Completed")
        case .failed: L10n.string("Failed")
        case .stopped: L10n.string("Stopped")
        }
    }

    private func header(caret: FontIcon?) -> Grid {
        let isRunning = item.phase == .running
        let fill = Border()
        fill.cornerRadius = ConversationStyle.corners(6)
        fill.background = (isRunning ? WindowsTheme.accent : WindowsTheme.subtleFill).brush
        if isRunning { fill.opacity = 0.08 }
        let mark = Grid()
        mark.width = 26
        mark.height = 26
        mark.children.append(fill)
        let (glyph, brush): (String, SolidColorBrush) = switch item.phase {
        case .running: (ConversationStyle.Glyph.gear, WindowsTheme.accent.brush)
        case .completed: (ConversationStyle.Glyph.check, WindowsTheme.secondaryText.brush)
        case .failed: (ConversationStyle.Glyph.warning, ConversationStyle.red.solid.brush)
        case .stopped: (ComposerParts.Glyph.stop, WindowsTheme.secondaryText.brush)
        }
        let icon = ConversationStyle.icon(glyph, size: 11, brush: brush)
        icon.horizontalAlignment = .center
        mark.children.append(icon)

        func small(_ words: String, _ tone: ConversationStyle.Tone) -> TextBlock {
            let block = ConversationStyle.text(words, size: ConversationStyle.captionSize, tone: tone, selectable: false,
                                               wraps: false)
            block.verticalAlignment = .center
            return block
        }
        let title = ConversationStyle.text(subagent.title, size: ConversationStyle.calloutSize, selectable: false, wraps: false)
        title.fontWeight = UWP.FontWeight(weight: 500)
        title.verticalAlignment = .center
        try? ToolTipService.setToolTip(title, subagent.title)
        headExtras = []
        let kind = subagent.kind ?? L10n.string("Subagent")
        if kind != subagent.title { headExtras.append(Self.capsule(small(kind, .tertiary))) }
        if subagent.isApproved { headExtras.append(ConversationWorkLines.allowedMark()) }
        model = small(modelLabel ?? "", .tertiary)
        headExtras.append(model)

        let words = ConversationWorkLines.wordsRow([(title, true)] + headExtras.map { ($0, false) }, spacing: Self.wordSpacing)
        words.verticalAlignment = .center
        headRoom = Grid()
        headRoom.children.append(words)
        headRoom.sizeChanged.addHandler { [weak self] _, _ in self?.fitHead() }
        let state = small(status, .secondary)
        if item.phase == .failed { state.foreground = ConversationStyle.red.solid.brush }
        let ring = isRunning ? DesignProgressParts.working(ConversationStyle.look.isDesign, size: 16, isLarge: true) : nil
        let end = ConversationStyle.row([ring, state].compactMap(\.self), spacing: 10)
        let line = Grid()
        line.minHeight = 26
        line.columnSpacing = 10
        SidebarStyle.columns(line, (caret == nil ? [] : [SidebarStyle.auto])
            + [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        for (column, part) in ([caret, mark, headRoom, end] as [FrameworkElement?]).compactMap({ $0 }).enumerated() {
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        return line
    }

    private func fitHead() {
        guard headRoom.actualWidth > 0 else { return }
        var room = headRoom.actualWidth - Self.leastTitle
        for extra in headExtras {
            extra.visibility = .visible
            try? extra.measure(.init(width: .infinity, height: .infinity))
            room -= Double(extra.desiredSize.width) + Self.wordSpacing
            extra.visibility = room >= 0 ? .visible : .collapsed
        }
    }

    private static func capsule(_ words: TextBlock) -> Border {
        words.fontWeight = UWP.FontWeight(weight: 500)
        let capsule = Border()
        SidebarStyle.least(18, of: capsule)
        capsule.padding = Thickness(left: 6, top: 0, right: 6, bottom: 0)
        capsule.cornerRadius = ConversationStyle.corners(9)
        capsule.background = WindowsTheme.subtleFill.brush
        capsule.verticalAlignment = .center
        capsule.child = words
        return capsule
    }

    private var modelLabel: String? {
        subagent.harnessLabel ?? actions?.modelNames()?.label(model: subagent.model) ?? subagent.model
    }

    private func drawDetails() {
        details.children.clear()
        details.visibility = isOpen ? .visible : .collapsed
        guard isOpen else { return }
        if let detail = subagent.detail, !detail.isEmpty {
            let words = ConversationStyle.text(detail, size: ConversationStyle.smallCodeSize, tone: .secondary)
            words.fontFamily = ConversationStyle.codeFont()
            details.children.append(words)
        }
        for (title, text) in [("Input", subagent.input), ("Output", subagent.output)] {
            guard let text, !text.isEmpty else { continue }
            details.children.append(ConversationWorkLines.section(L10n.string(title), text))
        }
    }

    private func follow() {
        generation += 1
        let current = generation
        guard actions != nil else { return show(readControls()) }
        show(withObservationTracking { readControls() } onChange: { [weak self] in
            Task { @MainActor in
                try? await Task.sleep(for: Self.pause)
                guard let self, self.generation == current else { return }
                self.follow()
            }
        })
    }

    private func readControls() -> Controls {
        var controls = Controls()
        controls.model = modelLabel
        guard let actions else { return controls }
        for (index, route) in subagent.routes.enumerated() {
            func add(_ action: Action, _ title: String, _ glyph: String, isEnabled: Bool = true) {
                controls.buttons.append(Control(route: index, action: action, title: L10n.string(title), glyph: glyph,
                                                isEnabled: isEnabled))
            }
            switch route {
            case let .codexThread(threadID):
                if actions.openThread != nil { add(.openThread(threadID), "Open child task", Self.openGlyph) }
            case let .harnessSubtask(reference, activityID):
                let activity = HarnessActivity(id: activityID, kind: subagent.kind ?? "", title: subagent.title,
                                               subtask: reference)
                if reference.hasConversation, actions.openSubtask != nil {
                    add(.openSubtask(activity), "Open child task", Self.openGlyph)
                }
                guard item.phase == .running, reference.taskID != nil, actions.controlsSubtasks() else { continue }
                let state = actions.state()
                let isStopping = state.stopping.contains(activityID), isMoving = state.movingToBackground.contains(activityID)
                if reference.toolUseID?.isEmpty == false, !subagent.isBackground, actions.runInBackground != nil {
                    add(.runInBackground(activity), isMoving ? "Moving to background" : "Run in background",
                        ConversationStyle.Glyph.compact, isEnabled: !isMoving && !isStopping)
                }
                if actions.stopSubtask != nil {
                    add(.stopSubtask(activity), isStopping ? "Stop requested" : "Stop task", ComposerParts.Glyph.stop,
                        isEnabled: !isStopping && !isMoving)
                }
                if let error = state.errors[activityID] { controls.errors.append(error) }
            case let .yardletAgent(agentID, prompt):
                guard let run = actions.run(agentID, prompt) else {
                    if actions.openRun != nil, let kept = agentID.flatMap(UUID.init(uuidString:)) {
                        add(.openRun(kept, name: subagent.title), "Open conversation", ConversationStyle.Glyph.message)
                    }
                    continue
                }
                switch run.state {
                case .waitingForApproval:
                    controls.progress = L10n.string("Needs approval")
                    controls.needsApproval = true
                case .queued:
                    controls.progress = L10n.string("Pending")
                default:
                    controls.progress = (run.state.isFinished ? run.answerLine : run.progressLine)
                        .map { TranscriptInlineContent(line: $0).plainText }
                }
                if actions.openRun != nil {
                    add(.openRun(run.id, name: run.name), "Open conversation", ConversationStyle.Glyph.message)
                }
                if !run.state.isFinished { add(.stopRun, "Stop task", ComposerParts.Glyph.stop) }
            }
        }
        return controls
    }

    private static let openGlyph = "\u{E72A}"

    private func show(_ next: Controls) {
        let label = next.model ?? ""
        if model.text != label {
            model.text = label
            fitHead()
        }
        progress.text = next.progress ?? ""
        progress.foreground = next.needsApproval ? ConversationStyle.orange.solid.brush : WindowsTheme.secondaryText.brush
        let hasProgress = next.progress != nil
        if next.buttons != controls.buttons || hasProgress != (controls.progress != nil) {
            progress.maxWidth = Self.progressWidth
            let held = KeptKeyboard(in: foot.view)
            foot.fill((hasProgress ? [progress] : []) + next.buttons.map(button))
            if let held {
                view.holdStill { if !held.returns(to: foot.view) { KeyboardRest.take(in: view) } }
            }
        }
        foot.view.visibility = next.buttons.isEmpty && !hasProgress ? .collapsed : .visible
        if next.errors != controls.errors {
            errors.children.clear()
            for error in next.errors { errors.children.append(ConversationWorkLines.errorText(error)) }
        }
        errors.visibility = next.errors.isEmpty ? .collapsed : .visible
        controls = next
    }

    private func button(_ control: Control) -> Button {
        let words = ConversationStyle.text(control.title, size: ConversationStyle.captionSize, selectable: false, wraps: false)
        words.foreground = WindowsTheme.accentText.brush
        words.verticalAlignment = .center
        let label = ConversationStyle.row([ConversationStyle.icon(control.glyph, size: 11, brush: WindowsTheme.accent.brush), words],
                                          spacing: 5)
        label.minHeight = 22
        let button = ConversationStyle.plainButton(label, name: control.title) { [weak self] in self?.perform(control) }
        button.margin = Thickness(left: 0, top: -3, right: 0, bottom: -3)
        try? AutomationProperties.setHelpText(button, subagent.title)
        KeptKeyboard.name(button, "\(control.kind) \(control.route)")
        PressUnderWay.show(!control.isEnabled, on: button)
        return button
    }

    private func perform(_ control: Control) {
        guard control.isEnabled, let actions else { return }
        switch control.action {
        case let .openThread(id): actions.openThread?(id)
        case let .openSubtask(activity): actions.openSubtask?(activity)
        case let .runInBackground(activity): actions.runInBackground?(activity)
        case let .stopSubtask(activity): actions.stopSubtask?(activity)
        case let .openRun(id, name): actions.openRun?(id, name)
        case .stopRun:
            guard subagent.routes.indices.contains(control.route),
                  case let .yardletAgent(agentID, prompt) = subagent.routes[control.route],
                  let run = actions.run(agentID, prompt) else { return }
            actions.stopRun(run)
        }
    }
}
