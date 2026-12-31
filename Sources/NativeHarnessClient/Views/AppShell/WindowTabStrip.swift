import SwiftUI

struct WindowTabBar<SelectedTitle: View>: View {
    let tabs: TitleBarTabs
    var windowLead: AnyView? = nil
    var history: TitleBarHistory? = nil
    @ViewBuilder let selectedTitle: () -> SelectedTitle

    @ViewBuilder
    var body: some View {
        if NewDesign.isOn { NewWindowTabBar(bar: self) } else { legacy }
    }

    private var legacy: some View {
        HStack(spacing: 0) {
            if let windowLead {
                windowLead.overlay(alignment: .bottom) {
                    Rectangle().fill(ParityTheme.separator).frame(height: 1)
                }
            }
            if let history {
                TitleBarHistoryNavigation(history: history)
                Rectangle().fill(ParityTheme.separator).frame(width: 1, height: 16)
                    .padding(.leading, ParitySpace.s8)
            }
            HStack(spacing: 0) {
                WindowTabStrip(tabs: tabs.tabs, selection: tabs.selection, onSelect: tabs.onSelect,
                               onClose: tabs.onClose, onCloseOthers: tabs.onCloseOthers, onNewTab: tabs.onNewTab,
                               onOpenTask: tabs.onOpenTask, onCloseToRight: tabs.onCloseToRight,
                               onTogglePin: tabs.onTogglePin, onReopenClosed: tabs.onReopenClosed,
                               canReopenClosed: tabs.canReopenClosed, selectedTitle: selectedTitle)
                    .layoutPriority(1)
                WindowDragRegion().frame(minWidth: 24, maxWidth: .infinity)
            }
            .padding(.trailing, ParitySpace.s8)
        }
        .frame(height: ParityTheme.windowTabBarHeight)
        .background(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                ParityTheme.sidebar
                Rectangle().fill(ParityTheme.separator).frame(height: 1)
            }
        }
        .accessibilitySortPriority(ParityAccessibility.titleBar)
        .focusSection()
    }
}

struct WindowTabStrip<SelectedTitle: View>: View {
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
    @ViewBuilder let selectedTitle: () -> SelectedTitle

    @Environment(\.windowDrag) private var drag
    @State private var frames = WindowStripFrames<WindowItem>()
    @State private var systemDropIndex: Int?
    @State private var token = UUID()

    var body: some View {
        HStack(spacing: 4) {
            GeometryReader { proxy in
                let pinnedCount = tabs.filter(\.isPinned).count
                let widths = WindowTabMetrics.widths(count: tabs.count - pinnedCount,
                                                     available: proxy.size.width - CGFloat(pinnedCount) * WindowTabMetrics.pinnedWidth)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: WindowTabMetrics.spacing) {
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                            let isSelected = tab.id == selection
                            let width = tab.isPinned ? WindowTabMetrics.pinnedWidth : (isSelected ? widths.shown : widths.other)
                            WindowTabButton(
                                tab: tab,
                                isSelected: isSelected,
                                menu: menu(for: index),
                                showsTitle: !tab.isPinned && (isSelected || width >= WindowTabMetrics.titledWidth),
                                showsDivider: index > 0 && !isSelected && tabs[index - 1].id != selection,
                                onSelect: { onSelect(tab.id) },
                                onClose: { onClose(tab.id) },
                                selectedTitle: selectedTitle
                            )
                            .frame(width: width)
                            .offset(x: slide(index, width: (frames.frame(of: draggedItem ?? tab.id)?.width ?? width)
                                                + WindowTabMetrics.spacing))
                            .zIndex(draggedIndex == index ? 2 : (isSelected ? 1 : 0))
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                if frames.place(tab.id, at: frame) { register() }
                            }
                            .overlay(alignment: .leading) {
                                if insertionIndex == index { TabInsertionMark().offset(x: -WindowTabMetrics.spacing - 1) }
                            }
                            .overlay(alignment: .trailing) {
                                if index == tabs.count - 1, insertionIndex == tabs.count {
                                    TabInsertionMark().offset(x: WindowTabMetrics.spacing + 1)
                                }
                            }
                            .id(tab.id)
                        }
                    }
                    .padding(.horizontal, WindowTabMetrics.inset)
                    .modifier(WindowTabTrack())
                    .frame(height: proxy.size.height, alignment: NewDesign.isOn ? .center : .bottom)
                    .animation(.easeOut(duration: 0.15), value: slideGap)
                }
            }
            .frame(maxWidth: WindowTabMetrics.idealWidth(count: tabs.count - tabs.filter(\.isPinned).count)
                       + CGFloat(tabs.filter(\.isPinned).count) * WindowTabMetrics.pinnedWidth)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if frames.placeStrip(at: frame) { register() }
            }
            .onDrop(of: [.yardletTaskReference], delegate: TaskDropOnStrip(
                strip: { frames.strip }, tabs: { orderedFrames }, index: $systemDropIndex,
                onDrop: { id, index in onOpenTask(id, tabs.indices.contains(index) ? tabs[index].id : nil) }))
            TitleBarIconButton(systemName: "plus", help: L10n.string("New Tab"), shortcut: MacShortcut.newTab.binding,
                               action: onNewTab)
                .padding(.top, NewDesign.isOn ? 0 : WindowTabMetrics.barHeight - WindowTabMetrics.tabHeight)
        }
        .onChange(of: tabs.map(\.id), initial: true) { register() }
        .onDisappear { drag?.removeWindowTabs(token: token) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Tabs"))
    }

    private var orderedFrames: [CGRect] { frames.frames(of: tabs.map(\.id)) }

    private func menu(for index: Int) -> WindowTabMenu {
        let tab = tabs[index]
        let canClose = !tab.isPinned
        return WindowTabMenu(
            close: canClose ? { onClose(tab.id) } : nil,
            closeOthers: tabs.contains { $0.id != tab.id && !$0.isPinned } ? { onCloseOthers(tab.id) } : nil,
            closeToRight: onCloseToRight.flatMap { action in
                tabs[(index + 1)...].contains { !$0.isPinned } ? { action(tab.id) } : nil
            },
            togglePin: onTogglePin.map { action in { action(tab.id) } },
            reopenClosed: onReopenClosed,
            canReopenClosed: canReopenClosed,
            isPinned: tab.isPinned
        )
    }

    private func register() {
        guard let strip = frames.dropStrip(listing: tabs.map(\.id)) else { return }
        drag?.setWindowTabs(strip, token: token)
    }

    private var draggedItem: WindowItem? {
        guard case let .windowTab(item)? = drag?.subject else { return nil }
        return item
    }

    private var draggedIndex: Int? {
        guard case let .windowTab(item)? = drag?.subject else { return nil }
        return tabs.firstIndex { $0.id == item }
    }

    private var slideGap: Int? {
        guard draggedIndex != nil, case let .windowTabs(index)? = drag?.target else { return nil }
        return index
    }

    private func slide(_ index: Int, width: CGFloat) -> CGFloat {
        drag?.slide(index: index, dragged: draggedIndex, gap: slideGap, width: width, tabs: orderedFrames) ?? 0
    }

    private var insertionIndex: Int? {
        if let systemDropIndex { return systemDropIndex }
        guard draggedIndex == nil, case let .windowTabs(index)? = drag?.target else { return nil }
        return index
    }

}

enum WindowTabMetrics {
    static let tabMaxWidth: CGFloat = WindowTabWidths.most
    static let tabMinWidth: CGFloat = WindowTabWidths.least
    static let spacing: CGFloat = 0
    static var inset: CGFloat { NewDesign.isOn ? NewWindowTabMetrics.trackInset : 10 }
    static var barHeight: CGFloat { ParityTheme.windowTabBarHeight }
    static var tabHeight: CGFloat { NewDesign.isOn ? NewWindowTabMetrics.tabHeight : 30 }
    static let cornerRadius: CGFloat = 8
    static let footRadius: CGFloat = 6

    static let shownMinWidth: CGFloat = WindowTabWidths.shownLeast
    static let newTabWidth: CGFloat = 34
    static let markWidth: CGFloat = WindowTabWidths.mark
    static let titledWidth: CGFloat = WindowTabWidths.titled
    static let pinnedWidth: CGFloat = WindowTabWidths.pinned

    static func widths(count: Int, available: CGFloat) -> (shown: CGFloat, other: CGFloat) {
        let room = available - inset * 2 - CGFloat(max(0, count - 1)) * spacing
        let widths = WindowTabWidths.widths(count: count, room: Double(room))
        return (CGFloat(widths.shown), CGFloat(widths.other))
    }

    static func idealWidth(count: Int) -> CGFloat {
        CGFloat(count) * tabMaxWidth + CGFloat(max(0, count - 1)) * spacing + inset * 2
    }
}

struct WindowTabMenu {
    var close: (() -> Void)?
    var closeOthers: (() -> Void)?
    var closeToRight: (() -> Void)?
    var togglePin: (() -> Void)?
    var reopenClosed: (() -> Void)?
    var canReopenClosed = false
    var isPinned = false
}

private struct WindowTabButton<SelectedTitle: View>: View {
    let tab: WindowTab
    let isSelected: Bool
    let menu: WindowTabMenu
    var showsTitle = true
    var showsDivider = false
    let onSelect: () -> Void
    let onClose: () -> Void
    @ViewBuilder let selectedTitle: () -> SelectedTitle
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.personalAgentTabMark) private var agentMark
    @Environment(\.personalAgentWatch) private var agentWatch
    @Environment(\.botTabFace) private var botFace

    private var hasUnreadUpdate: Bool {
        if tab.hasUnreadUpdate { return true }
        guard let watch = agentWatch else { return false }
        switch tab.id {
        case let .personalAgent(agent): return watch.unread[agent] != nil
        default: return false
        }
    }

    private var showsClose: Bool {
        menu.close != nil && (isSelected || isHovering && !NewDesign.isOn) && showsTitle
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if isSelected, tab.isPinned {
                mark.frame(width: 16, height: 16).allowsHitTesting(false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { TabDragHandle().help(helpText) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(.isSelected)
            } else if isSelected {
                HStack(spacing: 7) {
                    mark.frame(width: 16, height: 16).allowsHitTesting(false)
                    selectedTitle()
                    Spacer(minLength: 2)
                }
                .padding(.leading, 9)
                .padding(.trailing, showsClose ? 26 : 7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { TabDragHandle().help(helpText) }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(.isSelected)
            } else {
                Button(action: onSelect) {
                    HStack(spacing: 7) {
                        mark
                            .frame(width: 16, height: 16)
                        if showsTitle {
                            Text(tab.title)
                                .font(.parity(.control, weight: hasUnreadUpdate ? .semibold : .regular,
                                              scale: interfaceScale))
                                .foregroundStyle(.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 2)
                            if let status = tab.status, !showsClose {
                                SidebarTaskStatusView(status: status)
                            }
                        }
                    }
                    .padding(.leading, showsTitle ? 9 : 0)
                    .padding(.trailing, showsClose ? 26 : (showsTitle ? 7 : 0))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .parityPointer()
                .help(helpText)
                .accessibilityLabel(tab.title)
                .accessibilityValue(tab.status?.accessibilityName ?? "")
            }

            if showsClose {
                ParityTabCloseButton(help: ShortcutHelp.text(L10n.string("Close tab"),
                                                             isSelected ? MacShortcut.closeTab.binding : nil),
                                     accessibilityLabel: L10n.format("Close tab %@", tab.title), action: onClose)
                    .padding(.trailing, 3)
            }
        }
        .frame(height: WindowTabMetrics.tabHeight)
        .background { WindowTabGround(isSelected: isSelected, isHovering: isHovering, showsDivider: showsDivider) }
        .onHover { isHovering = $0 }
        .background(MiddleClickMonitor(action: menu.close))
        .contextMenu {
            if let togglePin = menu.togglePin {
                Button(L10n.string(menu.isPinned ? "Unpin Tab" : "Pin Tab"), action: togglePin)
                Divider()
            }
            Button(L10n.string("Close tab")) { menu.close?() }.disabled(menu.close == nil)
            Button(L10n.string("Close Other Tabs")) { menu.closeOthers?() }.disabled(menu.closeOthers == nil)
            Button(L10n.string("Close Tabs to the Right")) { menu.closeToRight?() }.disabled(menu.closeToRight == nil)
            if let reopenClosed = menu.reopenClosed {
                Divider()
                Button(L10n.string("Reopen Closed Tab"), action: reopenClosed).disabled(!menu.canReopenClosed)
            }
        }
        .windowDraggable(.windowTab(tab.id), preview: preview)
    }

    private var preview: WindowDragPreview {
        switch tab.kind {
        case .newTask: WindowDragPreview(title: tab.title, systemName: "square.and.pencil")
        case let .task(harness): WindowDragPreview(title: tab.title, harness: harness)
        case let .split(isVertical):
            WindowDragPreview(title: tab.title, systemName: isVertical ? "rectangle.split.1x2" : "rectangle.split.2x1")
        case .personalAgent: WindowDragPreview(title: tab.title, systemName: "circle.dotted")
        case .bot, .mail, .calendar, .notes: WindowDragPreview(title: tab.title, systemName: kindSymbol)
        }
    }

    private var kindSymbol: String {
        switch tab.kind {
        case .mail: SidebarTab.mail.symbol
        case .calendar: SidebarTab.calendar.symbol
        case .notes: SidebarTab.notes.symbol
        case .newTask, .task, .split, .personalAgent, .bot: "bubble.left"
        }
    }

    @ViewBuilder
    private var mark: some View {
        switch tab.kind {
        case .newTask:
            Image(systemName: "square.and.pencil")
                .font(.system(size: 11 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondaryText)
        case let .task(harness):
            HarnessIdentityIcon(harness: harness, size: 14)
        case let .split(isVertical):
            Image(systemName: isVertical ? "rectangle.split.1x2" : "rectangle.split.2x1")
                .font(.system(size: 11 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondaryText)
        case .personalAgent:
            if let agent = tab.id.personalAgent, let agentMark {
                agentMark.mark(agent)
            } else {
                Image(systemName: "circle.dotted")
                    .font(.system(size: 11 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondaryText)
            }
        case .bot:
            if case let .bot(id) = tab.id, let face = botFace?.face(id) {
                BotFaceView(source: face, size: 16)
            } else {
                kindImage
            }
        case .mail, .calendar, .notes:
            kindImage
        }
    }

    private var kindImage: some View {
        Image(systemName: kindSymbol)
            .font(.system(size: 11 * interfaceScale, weight: .medium))
            .foregroundStyle(.secondaryText)
    }

    private var helpText: String {
        var lines = [tab.title]
        if case let .task(harness) = tab.kind { lines.append(harness.displayName) }
        if let status = tab.status { lines.append(status.accessibilityName) }
        return lines.joined(separator: "\n")
    }
}

private struct WindowTabGround: View {
    let isSelected: Bool
    let isHovering: Bool
    let showsDivider: Bool

    var body: some View {
        if NewDesign.isOn {
            NewWindowTabGround(isSelected: isSelected, isHovering: isHovering)
        } else if isSelected {
            ZStack {
                WindowTabShape(closesBottom: true).fill(ParityTheme.canvas)
                WindowTabShape(closesBottom: false)
                    .stroke(ParityTheme.separator, lineWidth: 1)
                    .offset(y: -0.5)
            }
        } else {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering ? ParityTheme.hoverFill : .clear)
                    .padding(.horizontal, 2)
                    .padding(.vertical, 3)
                if showsDivider, !isHovering {
                    Rectangle().fill(ParityTheme.strongSeparator)
                        .frame(width: 1)
                        .padding(.vertical, 9)
                        .offset(x: -0.5)
                }
            }
        }
    }
}

private struct WindowTabTrack: ViewModifier {
    func body(content: Content) -> some View {
        if NewDesign.isOn { content.modifier(NewWindowTabTrack()) } else { content }
    }
}

struct WindowTabShape: Shape {
    var closesBottom: Bool

    func path(in rect: CGRect) -> Path {
        let radius = min(WindowTabMetrics.cornerRadius, rect.height / 2)
        let foot = WindowTabMetrics.footRadius
        var path = Path()
        path.move(to: CGPoint(x: rect.minX - foot, y: rect.maxY))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.minX, y: rect.maxY - foot), radius: foot)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                    tangent2End: CGPoint(x: rect.minX + radius, y: rect.minY), radius: radius)
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                    tangent2End: CGPoint(x: rect.maxX, y: rect.minY + radius), radius: radius)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - foot))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.maxX + foot, y: rect.maxY), radius: foot)
        if closesBottom { path.closeSubpath() }
        return path
    }
}

struct BotTabFace: Equatable {
    let face: @MainActor (String) -> BotFaceSource?

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

struct PersonalAgentTabMark: Equatable {
    let mark: @MainActor (PersonalAgentIdentity) -> AnyView

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension EnvironmentValues {
    @Entry var personalAgentTabMark: PersonalAgentTabMark? = nil
    @Entry var botTabFace: BotTabFace? = nil
}
