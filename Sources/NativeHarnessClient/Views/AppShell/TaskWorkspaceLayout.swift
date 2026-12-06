import AppKit
import SwiftUI

struct TaskWorkspaceMetrics: Equatable {
    let chatWidth: CGFloat
    let trailingWidth: CGFloat
    let upperHeight: CGFloat
    let terminalHeight: CGFloat
    let showsChat: Bool
    var railWidth: CGFloat = 0
    var railFits = false
    var panelPlacement: SidePanelPlacement?
    var conversationCover: CGFloat = 0
    var panelInset: CGFloat = 0

    var showsRail: Bool { railWidth > 0 }

    static let terminalClosingHeight: CGFloat = 80

    enum DragOutcome: Equatable {
        case close
        case size(CGFloat)
    }

    static func sidePanelDrag(from start: CGFloat, by translation: CGFloat, areaWidth: CGFloat) -> DragOutcome {
        let proposed = start - translation
        if proposed < SidePanelWidth.closingWidth { return .close }
        return .size(SidePanelWidth.clamped(proposed, areaWidth: areaWidth))
    }

    static func terminalDrag(from start: CGFloat, by translation: CGFloat, availableHeight: CGFloat,
                             trailing: Bool, interfaceScale: CGFloat = 1) -> DragOutcome {
        let proposed = start - translation
        if proposed < terminalClosingHeight { return .close }
        return .size(constrainedTerminalHeight(proposed, availableHeight: availableHeight, trailing: trailing,
                                               interfaceScale: interfaceScale))
    }

    static func resolve(size: CGSize, trailing: Bool, terminal: Bool, preferredWidth: CGFloat, preferredHeight: CGFloat,
                        expanded: Bool = false, interfaceScale: CGFloat = 1, rail: Bool = false) -> Self {
        let placement = trailing ? SidePanelPlacement(areaWidth: size.width, expanded: expanded) : nil
        let inset = placement?.floats == true ? SidePanelWidth.floatingInset : 0
        let panelWidth: CGFloat = switch placement {
        case nil: 0
        case .beside: SidePanelWidth.clamped(preferredWidth, areaWidth: size.width)
        case .over: SidePanelWidth.minimum
        case .sheet: max(0, size.width - SidePanelWidth.sheetPeek - inset)
        case .inPlace: size.width
        }
        let panelFootprint = panelWidth + inset
        let terminalHeight = terminal ? constrainedTerminalHeight(
            preferredHeight, availableHeight: size.height, trailing: trailing, interfaceScale: interfaceScale
        ) : 0
        let sessionWidth: CGFloat = switch placement {
        case nil, .sheet: size.width
        case .beside: size.width - panelWidth - SidePanelWidth.divider
        case .over: max(size.width - panelFootprint, SidePanelWidth.conversationShare)
        case .inPlace: 0
        }
        let railFits = (placement == nil || placement == .beside)
            && SessionRailPlacement.fits(sessionWidth: sessionWidth, panelOpen: trailing)
        let railWidth = rail && railFits ? SessionRailPlacement.width : 0
        return Self(
            chatWidth: sessionWidth - railWidth,
            trailingWidth: panelWidth,
            upperHeight: max(0, size.height - terminalHeight - (terminal ? 6 : 0)),
            terminalHeight: terminalHeight,
            showsChat: placement != .inPlace,
            railWidth: railWidth,
            railFits: railFits,
            panelPlacement: placement,
            conversationCover: placement == .over ? max(0, sessionWidth - (size.width - panelFootprint)) : 0,
            panelInset: inset
        )
    }

    static func constrainedTerminalHeight(
        _ preferred: CGFloat, availableHeight: CGFloat, trailing: Bool, interfaceScale: CGFloat = 1
    ) -> CGFloat {
        let available = max(0, availableHeight - 6)
        let readingHeight = (trailing ? 320.0 : 280.0) * interfaceScale
        let minimum = TaskWorkspaceSizes.minimumTerminalHeight
        let upperMinimum = min(readingHeight, max(0, available - minimum))
        return min(max(minimum, preferred), available - upperMinimum)
    }
}

enum SidePanelPlacement: Equatable {
    case beside
    case over
    case sheet
    case inPlace

    init(areaWidth: CGFloat, expanded: Bool) {
        if expanded {
            self = .inPlace
        } else if areaWidth < SidePanelWidth.conversationInView {
            self = .sheet
        } else {
            self = areaWidth >= SidePanelWidth.besideConversation ? .beside : .over
        }
    }

    var floats: Bool { self == .over || self == .sheet }
}

enum SidePanelWidth {
    static let minimum: CGFloat = 320
    static let conversationShare: CGFloat = TaskWorkspaceSizes.minimumConversationWidth
    static let divider: CGFloat = 6
    static let closingWidth: CGFloat = 160
    static let besideConversation: CGFloat = minimum + divider + conversationShare
    static let conversationInView: CGFloat = minimum + 352 + divider
    static let floatingInset: CGFloat = ParitySpace.s8
    static let sheetPeek: CGFloat = ParitySpace.s48

    static func maximum(areaWidth: CGFloat) -> CGFloat {
        max(minimum, areaWidth - divider - conversationShare)
    }

    static func clamped(_ width: CGFloat, areaWidth: CGFloat) -> CGFloat {
        min(max(minimum, width), maximum(areaWidth: areaWidth))
    }

    static func standard(areaWidth: CGFloat, windowHeight: CGFloat, keepsRail: Bool) -> CGFloat {
        var width = max(minimum, min(windowHeight * 1.6, areaWidth - 500), min(640, areaWidth - 352))
        if keepsRail {
            let besideRail = areaWidth - divider - SessionRailPlacement.minimumBesidePanelWidth
            if besideRail >= minimum { width = min(width, besideRail) }
        }
        return clamped(width, areaWidth: areaWidth)
    }

    static func width(ratio: Double, areaWidth: CGFloat) -> CGFloat {
        minimum + CGFloat(min(max(0, ratio), 1)) * (maximum(areaWidth: areaWidth) - minimum)
    }

    static func ratio(width: CGFloat, areaWidth: CGFloat) -> Double {
        let room = maximum(areaWidth: areaWidth) - minimum
        guard room > 0 else { return 0 }
        return Double((clamped(width, areaWidth: areaWidth) - minimum) / room)
    }

    static func resolve(_ preferences: TaskWorkspacePreferences, areaWidth: CGFloat, windowHeight: CGFloat,
                        keepsRail: Bool) -> CGFloat {
        if let ratio = preferences.panelWidthRatio { return width(ratio: ratio, areaWidth: areaWidth) }
        if preferences.panelWidth != TaskWorkspaceSizes.defaultPanelWidth {
            return clamped(preferences.panelWidth, areaWidth: areaWidth)
        }
        return standard(areaWidth: areaWidth, windowHeight: windowHeight, keepsRail: keepsRail)
    }
}

private struct TaskWindowHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

struct TaskAreaHeader {
    var height: CGFloat
    var isTitleBar: Bool
    var content: AnyView
}

struct WorkSurfaceHeaderRow: Equatable {
    var height: CGFloat
    var isTitleBar: Bool
}

private struct TaskAreaHeaderKey: EnvironmentKey {
    static var defaultValue: TaskAreaHeader? { nil }
}

private struct WorkSurfaceHeaderRowKey: EnvironmentKey {
    static let defaultValue: WorkSurfaceHeaderRow? = nil
}

private struct ConversationTrailingCoverKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var taskWindowHeight: CGFloat? {
        get { self[TaskWindowHeightKey.self] }
        set { self[TaskWindowHeightKey.self] = newValue }
    }

    var taskAreaHeader: TaskAreaHeader? {
        get { self[TaskAreaHeaderKey.self] }
        set { self[TaskAreaHeaderKey.self] = newValue }
    }

    var conversationTrailingCover: CGFloat {
        get { self[ConversationTrailingCoverKey.self] }
        set { self[ConversationTrailingCoverKey.self] = newValue }
    }

    var workSurfaceHeaderRow: WorkSurfaceHeaderRow? {
        get { self[WorkSurfaceHeaderRowKey.self] }
        set { self[WorkSurfaceHeaderRowKey.self] = newValue }
    }
}

private struct ClearOfFloatingPanel: ViewModifier {
    @Environment(\.conversationTrailingCover) private var cover

    func body(content: Content) -> some View {
        content.padding(.trailing, cover)
    }
}

extension View {
    func clearOfFloatingPanel() -> some View {
        modifier(ClearOfFloatingPanel())
    }
}

struct TaskWorkspaceLayout<Chat: View, Rail: View, Trailing: View, Bottom: View>: View {
    let showsTrailing: Bool
    let showsTerminal: Bool
    @Binding var preferences: TaskWorkspacePreferences
    var wantsRail = false
    var onRailFitChange: (Bool) -> Void = { _ in }
    let onReturnToChat: () -> Void
    var onCloseTrailing: () -> Void = {}
    var onCloseTerminal: () -> Void = {}
    @ViewBuilder let chat: () -> Chat
    @ViewBuilder let rail: () -> Rail
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let bottom: () -> Bottom
    @State private var startingWidth: CGFloat?
    @State private var startingHeight: CGFloat?
    @State private var startingPreferences: TaskWorkspacePreferences?
    @State private var shownChat = ShownChatWidth()
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.taskWindowHeight) private var windowHeight
    @Environment(\.taskAreaHeader) private var header
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let headerHeight = header?.height ?? 0
            let below = CGSize(width: proxy.size.width, height: max(0, proxy.size.height - headerHeight))
            let panelWidth = SidePanelWidth.resolve(
                preferences, areaWidth: proxy.size.width, windowHeight: windowHeight ?? proxy.size.height,
                keepsRail: wantsRail)
            let metrics = TaskWorkspaceMetrics.resolve(
                size: below, trailing: showsTrailing, terminal: showsTerminal,
                preferredWidth: panelWidth, preferredHeight: preferences.terminalHeight,
                expanded: preferences.isExpanded, interfaceScale: interfaceScale, rail: wantsRail
            )
            let panelInRow = header != nil && metrics.panelPlacement == .beside
            let trailingTop = panelInRow ? 0 : headerHeight
            let floats = metrics.panelPlacement?.floats == true
            let behindSheet = metrics.panelPlacement == .sheet
            let chatIsActive = metrics.showsChat && !behindSheet
            let chatWidth = shownChat.width(for: metrics, areaWidth: below.width)
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        HStack(spacing: 0) {
                            chat()
                                .frame(width: chatWidth, height: metrics.upperHeight)
                                .frame(width: metrics.showsChat ? (behindSheet ? below.width : chatWidth) : 0, alignment: .leading)
                                .contentShape(Rectangle()).clipped().opacity(metrics.showsChat ? 1 : 0)
                                .disabled(!chatIsActive).allowsHitTesting(chatIsActive)
                                .accessibilityHidden(!chatIsActive)
                                .environment(\.conversationTrailingCover, metrics.conversationCover)
                                .overlay {
                                    if behindSheet {
                                        Rectangle().fill(.black.opacity(colorScheme == .dark ? 0.32 : 0.12))
                                            .contentShape(Rectangle())
                                            .onTapGesture(perform: onReturnToChat)
                                            .accessibilityHidden(true)
                                    }
                                }
                            if metrics.showsRail {
                                rail()
                                    .frame(width: metrics.railWidth, height: metrics.upperHeight)
                                    .clipped()
                            }
                        }
                        .padding(.top, headerHeight)
                        .frame(width: floats ? max(0, proxy.size.width - metrics.trailingWidth - metrics.panelInset) : nil,
                               alignment: .leading)
                        if showsTrailing {
                            if metrics.panelPlacement == .beside {
                                resizeHandle(vertical: true)
                                    .frame(height: metrics.upperHeight + headerHeight - trailingTop)
                                    .padding(.top, trailingTop)
                                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                                        .onChanged { value in
                                            if startingWidth == nil {
                                                startingWidth = metrics.trailingWidth
                                                startingPreferences = preferences
                                            }
                                            guard value.translation.width != 0, let start = startingWidth else { return }
                                            switch TaskWorkspaceMetrics.sidePanelDrag(
                                                from: start, by: value.translation.width, areaWidth: proxy.size.width) {
                                            case .close: closeOnDrag(onCloseTrailing)
                                            case let .size(width): setPanelWidth(width, areaWidth: proxy.size.width)
                                            }
                                        }.onEnded { _ in endDrag() })
                                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                                        preferences.panelWidthRatio = nil
                                        preferences.panelWidth = TaskWorkspaceSizes.defaultPanelWidth
                                    })
                                    .accessibilityLabel(L10n.string("Resize side panel"))
                                    .accessibilityAdjustableAction { direction in
                                        setPanelWidth(metrics.trailingWidth + (direction == .increment ? 30 : -30),
                                                      areaWidth: proxy.size.width)
                                    }
                            }
                            VStack(spacing: 0) {
                                if !metrics.showsChat {
                                    Button(action: onReturnToChat) {
                                        Label(L10n.string("Back to conversation"), systemImage: "chevron.left")
                                    }
                                    .buttonStyle(.borderless).parityPointer().font(.callout)
                                    .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                    Divider()
                                }
                                trailing()
                                    .environment(\.workSurfaceExpansion, $preferences.isExpanded)
                                    .environment(\.workSurfaceBelowAreaHeader, header != nil && !panelInRow)
                                    .environment(\.workSurfaceHeaderRow, panelInRow ? header.map {
                                        WorkSurfaceHeaderRow(height: $0.height, isTitleBar: $0.isTitleBar)
                                    } : nil)
                            }
                            .frame(width: metrics.trailingWidth,
                                   height: max(0, metrics.upperHeight + headerHeight - trailingTop - 2 * metrics.panelInset))
                            .contentShape(Rectangle())
                            .floatingSurface(floats)
                            .onMacShortcutExit(perform: behindSheet ? onReturnToChat : nil)
                            .padding([.top, .trailing, .bottom], metrics.panelInset)
                            .padding(.top, trailingTop)
                        }
                    }
                    .frame(height: metrics.upperHeight + headerHeight, alignment: .top)
                    if showsTerminal {
                        resizeHandle(vertical: false)
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                                .onChanged { value in
                                    if startingHeight == nil {
                                        startingHeight = metrics.terminalHeight
                                        startingPreferences = preferences
                                    }
                                    guard value.translation.height != 0, let start = startingHeight else { return }
                                    switch TaskWorkspaceMetrics.terminalDrag(
                                        from: start, by: value.translation.height, availableHeight: below.height,
                                        trailing: showsTrailing, interfaceScale: interfaceScale) {
                                    case .close: closeOnDrag(onCloseTerminal)
                                    case let .size(height): preferences.terminalHeight = height
                                    }
                                }.onEnded { _ in endDrag() })
                            .simultaneousGesture(TapGesture(count: 2).onEnded {
                                preferences.terminalHeight = TaskWorkspaceSizes.defaultTerminalHeight
                            })
                            .accessibilityLabel(L10n.string("Resize terminal"))
                            .accessibilityAdjustableAction { direction in
                                preferences.terminalHeight = TaskWorkspaceMetrics.constrainedTerminalHeight(
                                    metrics.terminalHeight + (direction == .increment ? 30 : -30),
                                    availableHeight: below.height, trailing: showsTrailing, interfaceScale: interfaceScale
                                )
                            }
                        bottom().frame(height: metrics.terminalHeight).contentShape(Rectangle()).clipped()
                    }
                }
                .environment(\.taskAreaHeader, nil)
                if let header {
                    header.content
                        .frame(width: panelInRow ? metrics.chatWidth + metrics.railWidth : proxy.size.width,
                               height: header.height)
                        .environment(\.taskAreaHeader, nil)
                }
            }
            .onChange(of: metrics.railFits, initial: true) { _, fits in onRailFitChange(fits) }
            .onChange(of: showsTrailing && preferences.panelWidthRatio == nil
                        && preferences.panelWidth != TaskWorkspaceSizes.defaultPanelWidth, initial: true) { _, carries in
                guard carries else { return }
                preferences.panelWidthRatio = SidePanelWidth.ratio(width: preferences.panelWidth, areaWidth: proxy.size.width)
            }
        }
        .onChange(of: showsTrailing) { _, shown in
            if !shown {
                preferences.isExpanded = false
                startingWidth = nil
            }
        }
        .onChange(of: showsTerminal) { _, shown in
            if !shown { startingHeight = nil }
        }
    }

    private func setPanelWidth(_ width: CGFloat, areaWidth: CGFloat) {
        let width = SidePanelWidth.clamped(width, areaWidth: areaWidth)
        preferences.panelWidthRatio = SidePanelWidth.ratio(width: width, areaWidth: areaWidth)
        preferences.panelWidth = Double(width)
    }

    private func closeOnDrag(_ close: () -> Void) {
        if let startingPreferences { preferences = startingPreferences }
        endDrag()
        close()
    }

    private func endDrag() {
        startingWidth = nil
        startingHeight = nil
        startingPreferences = nil
    }

    private func resizeHandle(vertical: Bool) -> some View {
        Color.clear
            .frame(width: vertical ? 6 : nil, height: vertical ? nil : 6)
            .overlay {
                Rectangle().fill(ParityTheme.separator)
                    .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() }
                else { NSCursor.pop() }
            }
            .accessibilityElement()
    }
}

private final class ShownChatWidth {
    private var width: CGFloat?

    func width(for metrics: TaskWorkspaceMetrics, areaWidth: CGFloat) -> CGFloat {
        if metrics.showsChat, metrics.panelPlacement != .sheet { width = max(0, metrics.chatWidth) }
        return width ?? areaWidth
    }
}

private struct FloatingSurface: ViewModifier {
    let isFloating: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: isFloating ? ParityRadius.surface : 0, style: .continuous)
        let dark = colorScheme == .dark
        content
            .clipShape(shape)
            .overlay {
                if isFloating {
                    shape.strokeBorder(dark ? ParityTheme.strongSeparator : ParityTheme.separator, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .background {
                if isFloating {
                    shape.fill(ParityTheme.elevated)
                        .shadow(color: .black.opacity(dark ? 0.30 : 0.06), radius: 2, y: 1)
                        .shadow(color: .black.opacity(dark ? 0.45 : 0.14), radius: 18, y: 8)
                }
            }
    }
}

extension View {
    func floatingSurface(_ isFloating: Bool = true) -> some View {
        modifier(FloatingSurface(isFloating: isFloating))
    }
}
