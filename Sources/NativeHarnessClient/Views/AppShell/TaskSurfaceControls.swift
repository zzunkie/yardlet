import SwiftUI

extension TaskSurface {
    var shortcutCommand: MacShortcut {
        switch self {
        case .chat: .surfaceChat
        case .diff: .surfaceReview
        case .terminal: .surfaceTerminal
        case .browser: .surfaceBrowser
        }
    }
}

private struct TaskSurfaceShortcutButtons: View {
    let surfaces: [TaskSurface]
    let act: (TaskSurface) -> Void

    var body: some View {
        ForEach(surfaces) { surface in
            TaskSurfaceShortcutButton(surface: surface, act: act)
        }
    }
}

private struct TaskSurfaceShortcutButton: View {
    let surface: TaskSurface
    let act: (TaskSurface) -> Void

    var body: some View {
        Button { act(surface) } label: { EmptyView() }
            .keyboardShortcut(surface.shortcutCommand.binding)
            .focusable(false)
            .hidden()
            .accessibilityHidden(true)
    }
}

private struct TaskSurfaceButtonLabel: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let symbol: String
    let isActive: Bool
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 12 * interfaceScale))
            .foregroundStyle(isActive ? Color.primary : ParityTheme.text2)
            .frame(minWidth: ParityHeader.controlSize, minHeight: ParityHeader.controlSize)
            .background(isActive ? ParityTheme.selectedFill : (isHovering && isEnabled ? ParityTheme.hoverFill : .clear),
                        in: RoundedRectangle(cornerRadius: ParityHeader.controlRadius, style: .continuous))
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .animation(ParityMotion.easeOut(reduceMotion: reduceMotion, duration: 0.1), value: isHovering)
    }
}

enum TaskPanelSymbol {
    static let sessionRail = "list.bullet.rectangle"
    static let terminal = "terminal"
    static let sidePanel = "sidebar.right"
}

struct TaskSurfaceControls: View {
    let showsSessionRail: Bool
    let onToggleSessionRail: () -> Void
    @Binding var panelState: TaskSurfaceNavigationProjection.PanelState
    var focusedSurface: FocusState<TaskSurface?>.Binding?
    var isFolded = false
    var registersShortcuts = true
    var onActivate: () -> Void = {}
    var offersSessionRail = true
    var railCarriesItsToggle = false
    var unavailableSurfaces: Set<TaskSurface> = []
    var find: ConversationFindModel? = nil
    @Environment(\.taskKeyboardFocus) private var keyboardFocus
    @AppStorage(TerminalLocation.key) private var terminalLocation = TerminalLocation.bottom.rawValue

    private var toolbarSurfaces: [TaskSurface] {
        guard offersSessionRail else { return [.terminal, .browser] }
        return NewDesign.isOn ? [.terminal, .browser, .diff] : [.diff, .terminal, .browser]
    }

    private var shortcutSurfaces: [TaskSurface] {
        offersSessionRail ? TaskSurface.allCases : [.chat, .terminal, .browser]
    }

    var body: some View {
        Group {
            if isFolded {
                foldedMenu
            } else if NewDesign.isOn {
                glassBars
            } else {
                HStack(spacing: 4) {
                    if let find {
                        findButton(find)
                    }
                    ForEach(toolbarSurfaces) { surface in
                        button(surface)
                    }
                }
            }
        }
        .background {
            if registersShortcuts {
                TaskSurfaceShortcutButtons(
                    surfaces: shortcutSurfaces.filter { !unavailableSurfaces.contains($0) },
                    act: act
                )
            }
        }
        .fixedSize()
        .focusSection()
        .accessibilitySortPriority(ParityAccessibility.surfacePicker)
    }

    private var glassBars: some View {
        HStack(spacing: ParitySpace.s8) {
            DesignGlassBar {
                if let find { findButton(find) }
                ForEach(toolbarSurfaces.filter { $0 != .diff }) { button($0) }
            }
            if toolbarSurfaces.contains(.diff), !(railCarriesItsToggle && showsSessionRail) {
                DesignGlassBar(standsAlone: true) { button(.diff) }
            }
        }
    }

    private func button(_ surface: TaskSurface) -> some View {
        Button {
            press(surface)
        } label: {
            label(symbol(surface), isActive: isActive(surface))
        }
        .modifier(TaskSurfaceButtonLook(isActive: isActive(surface),
                                        isFocused: focusedSurface.map { $0.wrappedValue == surface }))
        .disabled(unavailableSurfaces.contains(surface))
        .modifier(OptionalSurfaceFocus(binding: focusedSurface, surface: surface))
        .accessibilityLabel(controlTitle(surface))
        .accessibilityAddTraits(isActive(surface) ? .isSelected : [])
        .accessibilityValue(isActive(surface) ? L10n.string("Selected") : "")
        .accessibilityHint(L10n.string("Show or hide this task panel"))
        .help(ShortcutHelp.text(controlTitle(surface), menuShortcut(surface)))
        .modifier(SurfaceKeyboardMove { move(from: surface, by: $0) })
    }

    private func findButton(_ find: ConversationFindModel) -> some View {
        Button {
            pressFind(find)
        } label: {
            label(Self.findSymbol, isActive: find.isPresented)
        }
        .modifier(TaskSurfaceButtonLook(isActive: find.isPresented))
        .accessibilityLabel(findTitle(find))
        .accessibilityAddTraits(find.isPresented ? .isSelected : [])
        .help(ShortcutHelp.text(findTitle(find), find.isPresented ? nil : MacShortcut.conversationFind.binding))
    }

    @ViewBuilder
    private func label(_ symbol: String, isActive: Bool) -> some View {
        if NewDesign.isOn {
            Image(systemName: symbol)
        } else {
            TaskSurfaceButtonLabel(symbol: symbol, isActive: isActive)
        }
    }

    private var foldedMenu: some View {
        TitleBarMenuButton(systemName: "ellipsis", help: L10n.string("More")) {
            if let find {
                Button {
                    pressFind(find)
                } label: {
                    Label(findTitle(find), systemImage: Self.findSymbol)
                }
            }
            ForEach(toolbarSurfaces) { surface in
                Button {
                    press(surface)
                } label: {
                    Label(controlTitle(surface), systemImage: symbol(surface))
                }
            }
        }
    }

    private func symbol(_ surface: TaskSurface) -> String {
        switch surface {
        case .browser: TaskPanelSymbol.sidePanel
        case .terminal: TaskPanelSymbol.terminal
        case .diff, .chat: NewDesign.isOn ? "info.circle" : TaskPanelSymbol.sessionRail
        }
    }

    private static let findSymbol = "magnifyingglass"

    private func findTitle(_ find: ConversationFindModel) -> String {
        L10n.string(find.isPresented ? "Close find" : "Find in chat")
    }

    private func pressFind(_ find: ConversationFindModel) {
        onActivate()
        if find.isPresented {
            find.close(fallingBackTo: keyboardFocus)
        } else {
            find.openFromKeyWindow()
        }
    }

    private func press(_ surface: TaskSurface) {
        onActivate()
        if surface == .diff { onToggleSessionRail() }
        else if surface == .browser { toggleWorkspace() }
        else { toggle(surface) }
    }

    private func act(_ surface: TaskSurface) {
        onActivate()
        toggle(surface)
    }

    private func menuShortcut(_ surface: TaskSurface) -> KeyboardShortcut? {
        switch surface {
        case .diff: MacShortcut.toggleSessionRail.binding
        case .browser: MacShortcut.toggleSidePanel.binding
        case .terminal: MacShortcut.toggleTerminal.binding
        case .chat: nil
        }
    }

    private func controlTitle(_ surface: TaskSurface) -> String {
        if surface == .diff { return L10n.string(showsSessionRail ? "Hide session rail" : "Show session rail") }
        if surface == .browser { return TaskCommandTitle.sidePanel(isShown: panelState.trailingSurfaceID != nil) }
        if surface == .terminal { return TaskCommandTitle.terminal(isShown: panelState.showsTerminal) }
        return surface.displayName
    }


    private func toggleWorkspace() {
        panelState = TaskSurfaceNavigationProjection.toggledPanelState(
            current: panelState, targetID: TaskSurfaceNavigationProjection.sidePanelToggleID
        )
        focusedSurface?.wrappedValue = nil
        if panelState.trailingSurfaceID != nil, !ParityInteraction.currentEventIsKeyboard {
            keyboardFocus?.cancel()
            return
        }
        keyboardFocus?.move(to: TaskFocusTarget.visibleContent(in: panelState))
    }

    private func toggle(_ surface: TaskSurface) {
        panelState = TaskSurfaceNavigationProjection.toggledPanelState(
            current: panelState, targetID: surface.rawValue,
            terminalLocation: TerminalLocation(rawValue: terminalLocation) ?? .bottom
        )
        focusedSurface?.wrappedValue = nil
        keyboardFocus?.move(to: .destination(for: surface, panels: panelState))
    }

    private func move(from current: TaskSurface, by offset: Int) {
        guard let id = TaskSurfaceNavigationProjection.targetSurfaceID(
            in: toolbarSurfaces.map(\.rawValue),
            focusedID: current.rawValue,
            offset: offset
        ), let surface = TaskSurface(rawValue: id) else { return }
        focusedSurface?.wrappedValue = surface
    }

    private func isActive(_ surface: TaskSurface) -> Bool {
        switch surface {
        case .chat: panelState.trailingSurfaceID == nil && !panelState.isTerminalPresented
        case .diff: showsSessionRail
        case .browser: panelState.trailingSurfaceID != nil
        case .terminal: panelState.showsTerminal
        }
    }
}

private struct TaskSurfaceButtonLook: ViewModifier {
    let isActive: Bool
    var isFocused: Bool? = nil

    func body(content: Content) -> some View {
        if NewDesign.isOn, let isFocused {
            content.buttonStyle(DesignGlassToolStyle(isOn: isActive)).designFocusRing(in: Capsule(), isFocused: isFocused)
        } else if NewDesign.isOn {
            content.buttonStyle(DesignGlassToolStyle(isOn: isActive)).designFocusRing(in: Capsule())
        } else {
            content.buttonStyle(.borderless).parityPointer()
        }
    }
}

private struct OptionalSurfaceFocus: ViewModifier {
    let binding: FocusState<TaskSurface?>.Binding?
    let surface: TaskSurface

    func body(content: Content) -> some View {
        if let binding {
            content.focused(binding, equals: surface)
        } else {
            content
        }
    }
}


private struct SurfaceKeyboardMove: ViewModifier {
    var move: (Int) -> Void

    func body(content: Content) -> some View {
        content.onMoveCommand { direction in
            if direction == .left, !MacShortcut.leftItem.isCustomized { move(-1) }
            if direction == .right, !MacShortcut.rightItem.isCustomized { move(1) }
        }
        .onKeyPress { press in
            if MacShortcut.leftItem.isCustomized, MacShortcut.leftItem.matches(press) { move(-1); return .handled }
            if MacShortcut.rightItem.isCustomized, MacShortcut.rightItem.matches(press) { move(1); return .handled }
            return .ignored
        }
    }
}
