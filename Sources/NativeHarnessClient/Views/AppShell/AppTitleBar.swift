import AppKit
import SwiftUI

struct TitleBarSidebarPart: View {
    let isSidebarVisible: Bool
    let width: CGFloat
    let onToggleSidebar: () -> Void
    let onNewTask: () -> Void
    var activityToggle: ActivityViewToggle? = nil
    var height: CGFloat = ParityTheme.titleBarHeight

    static var collapsedWidth: CGFloat { collapsedWidth(scale: 1) }

    static func collapsedWidth(scale: CGFloat) -> CGFloat {
        NewDesign.isOn ? NewTitleBarMetrics.sidebarCollapsedWidth(scale: scale) : 154
    }

    @ViewBuilder
    var body: some View {
        if NewDesign.isOn { NewTitleBarSidebarPart(part: self) } else { legacy }
    }

    private var legacy: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 66)
            ParityIconButton(
                systemName: "sidebar.left",
                help: isSidebarVisible ? L10n.string("Hide sidebar") : L10n.string("Show sidebar"),
                shortcut: MacShortcut.toggleSidebar.binding,
                action: onToggleSidebar
            )
            WindowDragRegion().frame(minWidth: 4, maxWidth: .infinity)
            if isSidebarVisible, let activityToggle {
                ActivityViewButton(toggle: activityToggle)
            }
            ParityIconButton(
                systemName: "square.and.pencil",
                help: L10n.string("New task"),
                shortcut: MacShortcut.newTask.binding,
                action: onNewTask
            )
        }
        .padding(.trailing, 7)
        .frame(width: width, height: height)
        .background(ParityTheme.sidebar)
        .accessibilitySortPriority(ParityAccessibility.titleBar)
        .focusSection()
    }
}

struct TitleBarHistory {
    var goBack: (() -> Void)?
    var goForward: (() -> Void)?
}

struct TitleBarHistoryNavigation: View {
    let history: TitleBarHistory

    static func width(scale: CGFloat = 1) -> CGFloat {
        NewDesign.isOn ? NewTitleBarMetrics.historyLead + NewTitleBarMetrics.historyWidth(scale: scale)
            : ParitySpace.s8 + ParityHeader.controlSize * 2 + spacing
    }
    private static let spacing: CGFloat = 2

    @ViewBuilder
    var body: some View {
        if NewDesign.isOn { NewTitleBarHistory(history: history) } else { legacy }
    }

    private var legacy: some View {
        HStack(spacing: Self.spacing) {
            ParityHeaderButton(systemName: "chevron.left", help: L10n.string("Back"),
                               shortcut: MacShortcut.back.binding) { history.goBack?() }
                .disabled(history.goBack == nil)
            ParityHeaderButton(systemName: "chevron.right", help: L10n.string("Forward"),
                               shortcut: MacShortcut.forward.binding) { history.goForward?() }
                .disabled(history.goForward == nil)
        }
        .padding(.leading, ParitySpace.s8)
        .fixedSize()
    }
}

struct TitleBarTabs {
    let tabs: [WindowTab]
    let selection: WindowItem
    let onSelect: (WindowItem) -> Void
    let onClose: (WindowItem) -> Void
    let onCloseOthers: (WindowItem) -> Void
    let onNewTab: () -> Void
    var onOpenTask: (UUID, WindowItem?) -> Void = { _, _ in }
    var onCloseToRight: ((WindowItem) -> Void)? = nil
    var onTogglePin: ((WindowItem) -> Void)? = nil
    var onReopenClosed: (() -> Void)? = nil
    var canReopenClosed = false
}

struct IntegratedTitleBar: View {
    let session: SessionRecord?
    let isSidebarVisible: Bool
    let isAttached: Bool
    let showsSessionRail: Bool
    let onToggleSessionRail: () -> Void
    var sessionRail: SessionRailWindowState? = nil
    @Binding var panelState: TaskSurfaceNavigationProjection.PanelState
    var focusedSurface: FocusState<TaskSurface?>.Binding
    let onToggleSidebar: () -> Void
    let onNewTask: () -> Void
    let onResume: (SessionRecord) -> Void
    let onRename: (SessionRecord) -> Void
    var onRenameFromConversation: ((SessionRecord) -> Void)? = nil
    let onTogglePinned: (SessionRecord) -> Void
    let onArchive: (SessionRecord) -> Void
    let onBackToConversation: (SessionRecord) -> Void
    var projectName: (SessionRecord) -> String = { $0.workspaceURL.lastPathComponent }
    var projectMoveOptions: (SessionRecord) -> TaskProjectMove.Options = { _ in .none }
    var onMoveToProject: (SessionRecord, Project?) -> Void = { _, _ in }
    var onMakeProject: ((SessionRecord) -> Void)? = nil
    var accountName: ((SessionRecord) -> String?)? = nil
    var onChooseAccount: ((SessionRecord) -> Void)? = nil
    var canOpenOriginalConversation: (SessionRecord) -> Bool = { _ in false }
    var onOpenOriginalConversation: ((SessionRecord) -> Void)? = nil
    var pullRequest: TaskPullRequest? = nil
    var otherPullRequests: [TaskPullRequest] = []
    var onOpenPullRequest: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var servers: (SessionRecord) -> [TaskServerPort] = { _ in [] }
    var onOpenServer: (SessionRecord, TaskServerPort) -> Void = { _, _ in }
    var conversationFind: ConversationFindModel? = nil
    var draftPanels: Binding<TaskSurfaceNavigationProjection.PanelState>? = nil
    var isBelowTabBar = false
    var title: String? = nil
    var accessory: AnyView? = nil
    var history: TitleBarHistory? = nil

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.windowDrag) private var drag
    @State private var headerWidth: CGFloat = .infinity
    @State private var frames = WindowStripFrames<WindowItem>()
    @State private var token = UUID()

    private var headerActions: TaskHeaderActions {
        TaskHeaderActions(
            accountName: accountName, isAttached: { [isAttached] _ in isAttached }, onResume: onResume, onRename: onRename,
            onRenameFromConversation: onRenameFromConversation, onTogglePinned: onTogglePinned, onArchive: onArchive, onBackToConversation: onBackToConversation,
            projectName: projectName, projectMoveOptions: projectMoveOptions, onMoveToProject: onMoveToProject,
            onMakeProject: onMakeProject,
            onChooseAccount: onChooseAccount, canOpenOriginalConversation: canOpenOriginalConversation,
            onOpenOriginalConversation: onOpenOriginalConversation,
            pullRequest: { [pullRequest] _ in pullRequest },
            otherPullRequests: { [otherPullRequests] _ in otherPullRequests }, onOpenPullRequest: onOpenPullRequest,
            servers: servers, onOpenServer: onOpenServer)
    }

    private var isFolded: Bool {
        TaskHeaderFold.folds(headerWidth: headerWidth, interfaceScale: interfaceScale)
    }

    private var height: CGFloat { isBelowTabBar ? ParityTheme.areaHeaderHeight : ParityTheme.titleBarHeight }

    var body: some View {
        HStack(spacing: 0) {
            if !isSidebarVisible, !isBelowTabBar {
                TitleBarSidebarPart(isSidebarVisible: false, width: TitleBarSidebarPart.collapsedWidth,
                                    onToggleSidebar: onToggleSidebar, onNewTask: onNewTask)
                if !NewDesign.isOn { Rectangle().fill(ParityTheme.separator).frame(width: 1) }
            }
            if let history, !isBelowTabBar {
                TitleBarHistoryNavigation(history: history)
                    .frame(maxHeight: .infinity)
                    .background(ParityTheme.canvas)
            }

            HStack(spacing: 8) {
                if let session {
                    TaskHeaderIdentity(session: session, actions: headerActions)
                        .id(session.id)
                        .layoutPriority(1)
                    if isDropTarget { TabInsertionMark() }
                    dragRegion.frame(minWidth: 8, maxWidth: .infinity)
                    controls
                } else if let accessory {
                    accessory
                } else {
                    if let title {
                        Text(title)
                            .font(.system(size: 13 * interfaceScale, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .allowsHitTesting(false)
                    }
                    dragRegion.frame(maxWidth: .infinity)
                    controls
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if frames.placeStrip(at: frame) { registerAsTabBar() }
            }
            .background(ParityTheme.canvas)
        }
        .frame(height: height)
        .accessibilitySortPriority(ParityAccessibility.titleBar)
        .focusSection()
        .onChange(of: isBelowTabBar, initial: true) { registerAsTabBar() }
        .onDisappear { drag?.removeWindowTabs(token: token) }
    }

    private func registerAsTabBar() {
        guard !isBelowTabBar, session != nil, frames.strip != .zero else {
            return drag?.removeWindowTabs(token: token) ?? ()
        }
        drag?.setWindowTabs(WindowDropGeometry.Strip(frame: frames.strip, tabs: []), token: token)
    }

    @ViewBuilder
    private var dragRegion: some View {
        if isBelowTabBar { Color.clear } else { WindowDragRegion() }
    }

    private var isDropTarget: Bool {
        guard !isBelowTabBar, case .windowTabs? = drag?.target else { return false }
        return true
    }

    @ViewBuilder
    private var controls: some View {
        if let session {
            TaskSurfaceControls(showsSessionRail: sessionRail?.isOnScreen(session.id) ?? showsSessionRail,
                                onToggleSessionRail: onToggleSessionRail,
                                panelState: $panelState, focusedSurface: focusedSurface, isFolded: isFolded,
                                railCarriesItsToggle: sessionRail?.isInline(session.id) == true, find: conversationFind)
                .id(session.id)
        } else if let draftPanels {
            TaskSurfaceControls(showsSessionRail: false, onToggleSessionRail: {},
                                panelState: draftPanels, focusedSurface: focusedSurface,
                                isFolded: isFolded, offersSessionRail: false)
        }
    }
}

struct WindowChromeAlignmentAnchor: View {
    var rowHeight: CGFloat = ParityTheme.titleBarHeight

    var body: some View {
        WindowChromeAlignment(targetCenterFromTop: rowHeight / 2,
                              leading: NewDesign.isOn ? NewTitleBarMetrics.trafficLightsLead : nil)
    }
}

struct WindowTabTitle: View {
    let title: String
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Text(title)
            .font(.parity(.control, weight: .medium, scale: interfaceScale))
            .lineLimit(1)
            .truncationMode(.tail)
            .allowsHitTesting(false)
    }
}

struct ActivityViewButton: View {
    let toggle: ActivityViewToggle
    @State private var isHovering = false

    var body: some View {
        Button(action: toggle.toggle) {
            icon
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 30)
                .background {
                    Circle().fill(toggle.isOn ? ParityTheme.selectedFill : (isHovering ? ParityTheme.hoverFill : .clear))
                }
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(ShortcutHelp.text(toggle.help, MacShortcut.toggleActivityView.binding))
        .accessibilityLabel(toggle.accessibilityLabel)
        .accessibilityHint(L10n.string("See chats that are unread, active, or awaiting a response"))
        .accessibilityAddTraits(toggle.isOn ? .isSelected : [])
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var icon: some View {
        if toggle.needsAttention {
            Image(systemName: "bell.badge")
                .symbolRenderingMode(.palette)
                .foregroundStyle(ParityTheme.accent, Color.primary)
        } else {
            Image(systemName: "bell")
                .foregroundStyle(.primary)
        }
    }
}

private struct WindowChromeAlignment: NSViewRepresentable {
    let targetCenterFromTop: CGFloat
    let leading: CGFloat?

    func makeNSView(context: Context) -> WindowChromeAlignmentView {
        WindowChromeAlignmentView(targetCenterFromTop: targetCenterFromTop, leading: leading)
    }

    func updateNSView(_ nsView: WindowChromeAlignmentView, context: Context) {
        nsView.targetCenterFromTop = targetCenterFromTop
        nsView.leading = leading
        nsView.applyAlignment()
    }
}

private final class WindowChromeAlignmentView: NSView {
    var targetCenterFromTop: CGFloat
    var leading: CGFloat?
    private var isAligning = false
    private var observedButtons: [ObjectIdentifier] = []

    init(targetCenterFromTop: CGFloat, leading: CGFloat?) {
        self.targetCenterFromTop = targetCenterFromTop
        self.leading = leading
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            removeButtonObservers()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func layout() {
        super.layout()
        applyAlignment()
    }

    private func observe(_ buttons: [NSButton]) {
        let identifiers = buttons.map(ObjectIdentifier.init)
        guard identifiers != observedButtons else { return }
        removeButtonObservers()
        observedButtons = identifiers
        for button in buttons {
            NotificationCenter.default.addObserver(self, selector: #selector(buttonFrameDidChange),
                                                   name: NSView.frameDidChangeNotification, object: button)
        }
    }

    @objc private func buttonFrameDidChange(_ notification: Notification) {
        guard !isAligning else { return }
        needsLayout = true
    }

    private func removeButtonObservers() {
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
        observedButtons.removeAll()
    }

    func applyAlignment() {
        guard let window else { return }
        isAligning = true
        defer { isAligning = false }
        if window.titlebarSeparatorStyle != .none {
            window.titlebarSeparatorStyle = .none
        }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap(window.standardWindowButton)
        observe(buttons)

        let targetYInHeader = isFlipped
            ? bounds.minY + targetCenterFromTop
            : bounds.maxY - targetCenterFromTop
        let targetCenterInWindow = convert(NSPoint(x: bounds.midX, y: targetYInHeader), to: nil)
        let step = buttons.count > 1 ? buttons[1].frame.minX - buttons[0].frame.minX : 0
        for (index, button) in buttons.enumerated() {
            guard button.window === window, let bar = button.superview else { continue }
            let originY = bar.convert(targetCenterInWindow, from: nil).y - button.frame.height / 2
            let originX = leading.map { bar.convert(NSPoint(x: $0, y: 0), from: nil).x + step * CGFloat(index) }
                ?? button.frame.origin.x
            guard abs(button.frame.origin.y - originY) > 0.25 || abs(button.frame.origin.x - originX) > 0.25 else { continue }
            button.setFrameOrigin(NSPoint(x: originX, y: originY))
        }
    }
}

struct WindowInitialFocusReset: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowInitialFocusResetView {
        WindowInitialFocusResetView()
    }

    func updateNSView(_ nsView: WindowInitialFocusResetView, context: Context) {}
}

final class WindowInitialFocusResetView: NSView {
    private var didResetInitialFocus = false
    private var keyWindowObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeKeyWindowObserver()
        guard let window, !didResetInitialFocus else { return }
        if window.isKeyWindow {
            scheduleInitialFocusReset(in: window)
        } else {
            keyWindowObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                Task { @MainActor in
                    guard let self, let window else { return }
                    self.scheduleInitialFocusReset(in: window)
                }
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            removeKeyWindowObserver()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func scheduleInitialFocusReset(in window: NSWindow) {
        guard !didResetInitialFocus else { return }
        didResetInitialFocus = true
        removeKeyWindowObserver()
        let userActivatedWindow = ParityInteraction.currentEventIsFocusInteraction
        DispatchQueue.main.async { [weak window] in
            guard !userActivatedWindow, !ParityInteraction.currentEventIsFocusInteraction else { return }
            if window?.firstResponder is NSTextView || window?.firstResponder is NSTextField {
                return
            }
            window?.makeFirstResponder(nil)
        }
    }

    private func removeKeyWindowObserver() {
        guard let keyWindowObserver else { return }
        NotificationCenter.default.removeObserver(keyWindowObserver)
        self.keyWindowObserver = nil
    }
}
