import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct SessionRailActions {
    var onChoose: (ComposerSessionChoice) -> Void = { _ in }
    var prepareModels: ((_ hasChoices: Bool) async -> Void)?
    var onPrepareSettings: () async -> Void = {}
    var accountMenu: SessionRailAccountMenu?
    var compact: ComposerContextUsageDetails.Compact? = nil
    var connectors: ComposerConnectorEnvironment? = nil
    var refreshConnectors: () async -> Void = {}
    var backgroundTasks: HarnessActivityActions? = nil
    var openTaskOutput: ((HarnessActivity) -> Void)? = nil
    var terminals: SessionRailTerminalActions? = nil
    var openSchedule: ((UUID) -> Void)? = nil
    var agents: SessionRailAgentActions? = nil
    var openBrowser: (() -> Void)? = nil
    var openChanges: () -> Void = {}
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var revealInFinder: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var pullRequest: SessionRailPullRequestActions? = nil
    var otherPullRequest: ((TaskPullRequest) -> SessionRailPullRequestActions?)? = nil
    var toggleInfo: (() -> Void)? = nil

    func acting(on other: TaskPullRequest) -> SessionRailActions {
        var actions = self
        actions.pullRequest = otherPullRequest?(other)
        return actions
    }
}

@MainActor
struct SessionRailPullRequestActions {
    var refresh: () -> Void = {}
    var loadLog: (PullRequestDetail.Check) -> Void = { _ in }
    var closeLog: (PullRequestDetail.Check) -> Void = { _ in }
    var rerunFailed: ([PullRequestDetail.Check]) -> Void = { _ in }
    var requestMerge: (PullRequestMergeRequest.Kind) -> Void = { _ in }
    var confirmMerge: () -> Void = {}
    var cancelMerge: () -> Void = {}
    var setAutoFix: (Bool) -> Void = { _ in }
    var draftFix: (String) -> Void = { _ in }
}

struct SessionRailScrollView<Content: View>: View {
    var isRaised = false
    var alignment: HorizontalAlignment = .center
    @ViewBuilder let content: Content
    @State private var outerWidth: CGFloat = 0
    @State private var viewportWidth: CGFloat = 0

    var body: some View {
        ScrollView(.vertical) {
            content
                .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .top))
                .padding(.top, ParitySpace.s12)
                .padding(.bottom, ParitySpace.s16)
                .padding(.leading, isRaised ? ParitySpace.s12 : ParitySpace.s4)
                .padding(.trailing, Self.trailingInset(scroller: scroller))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { Self.settle(&viewportWidth, $0) }
        }
        .scrollIndicators(.automatic)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { Self.settle(&outerWidth, $0) }
        .frame(width: SessionRailPlacement.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(isRaised ? ParityTheme.elevated : ParityTheme.canvas)
    }

    private var scroller: CGFloat {
        outerWidth > 0 && viewportWidth > 0 ? max(0, outerWidth - viewportWidth) : 0
    }

    static func trailingInset(scroller: CGFloat) -> CGFloat {
        scroller > 0.5 ? max(ParitySpace.s4, ParitySpace.s12 - scroller) : ParitySpace.s12
    }

    private static func settle(_ width: inout CGFloat, _ next: CGFloat) {
        if abs(next - width) > 0.5 { width = next }
    }
}

struct SessionRailView: View {
    let content: SessionRailContent
    @Binding var folds: SessionRailFolds
    let preferences: SessionRailPreferenceStore
    var actions = SessionRailActions()
    var isRaised = false

    @State private var draggedKind: SessionRailCardKind?
    @State private var dropTarget: SessionRailCardKind?

    private var cards: [SessionRailCardKind] { content.cards(preferences.preferences) }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.sessionRail)
#endif
        SessionRailScrollView(isRaised: isRaised) {
            VStack(spacing: SessionRailPlacement.cardSpacing) {
                ForEach(cards) { kind in
                    SessionRailCard(
                        kind: kind,
                        rollup: content.rollup(kind),
                        meter: content.meter(kind),
                        isFolded: folds.isFolded(kind),
                        isDropTarget: dropTarget == kind && draggedKind != kind,
                        onToggle: { toggle(kind) },
                        menu: { headerMenu },
                        moveUp: canMove(kind, by: -1) ? { move(kind, by: -1) } : nil,
                        moveDown: canMove(kind, by: 1) ? { move(kind, by: 1) } : nil,
                        dragItem: {
                            draggedKind = kind
                            return NSItemProvider(object: kind.rawValue as NSString)
                        }
                    ) {
                        SessionRailCardBody(kind: kind, content: content, actions: actions)
                    }
                    .onDrop(of: [UTType.plainText], delegate: SessionRailDropDelegate(
                        target: kind, dragged: $draggedKind, dropTarget: $dropTarget,
                        onDrop: { dragged in preferences.update { $0.move(dragged, before: kind) } }))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Session details"))
    }

    private func toggle(_ kind: SessionRailCardKind) {
        let folding = !folds.isFolded(kind)
        if NSEvent.modifierFlags.contains(.option) {
            folds.setAll(folded: folding)
        } else {
            folds.setFolded(kind, folding)
        }
    }

    private func canMove(_ kind: SessionRailCardKind, by offset: Int) -> Bool {
        guard let index = cards.firstIndex(of: kind) else { return false }
        return cards.indices.contains(index + offset)
    }

    private func move(_ kind: SessionRailCardKind, by offset: Int) {
        let shown = cards
        preferences.update { $0.move(kind, by: offset, among: shown) }
    }

    @ViewBuilder private var headerMenu: some View {
        Menu(L10n.string("Show")) {
            ForEach(SessionRailCardKind.allCases.filter { $0.canHide && Self.drawnKinds.contains($0) }) { kind in
                Toggle(kind.title, isOn: Binding(
                    get: { !preferences.preferences.isHidden(kind) },
                    set: { shown in preferences.update { $0.setHidden(kind, !shown) } }))
            }
        }
        Divider()
        Button(L10n.string("Reset to defaults")) {
            preferences.update { $0.reset() }
            folds = SessionRailFolds()
        }
    }

    static let drawnKinds: Set<SessionRailCardKind> = [
        .environment, .settings, .context, .usage, .connectors, .progress, .outputs, .changes, .suggestions,
        .agents, .backgroundTasks, .preview
    ]
}

private struct SessionRailDropDelegate: DropDelegate {
    let target: SessionRailCardKind
    @Binding var dragged: SessionRailCardKind?
    @Binding var dropTarget: SessionRailCardKind?
    let onDrop: (SessionRailCardKind) -> Void

    func dropEntered(info: DropInfo) { dropTarget = target }

    func dropExited(info: DropInfo) { if dropTarget == target { dropTarget = nil } }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            dragged = nil
            dropTarget = nil
        }
        guard let dragged, dragged != target else { return false }
        onDrop(dragged)
        return true
    }
}

struct SessionRailCard<HeaderMenu: View, Content: View>: View {
    let kind: SessionRailCardKind
    let rollup: String?
    let meter: Double?
    let isFolded: Bool
    var isDropTarget = false
    let onToggle: () -> Void
    @ViewBuilder let menu: () -> HeaderMenu
    var moveUp: (() -> Void)? = nil
    var moveDown: (() -> Void)? = nil
    var dragItem: () -> NSItemProvider = { NSItemProvider() }
    @ViewBuilder let content: () -> Content

    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !isFolded {
                content()
                    .font(.parity(.caption, scale: interfaceScale))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ParitySpace.s12)
                    .padding(.bottom, ParitySpace.s12)
            }
        }
        .background(ParityTheme.canvas, in: RoundedRectangle(cornerRadius: ParityRadius.row))
        .overlay {
            RoundedRectangle(cornerRadius: ParityRadius.row)
                .strokeBorder(isDropTarget ? ParityTheme.accent.opacity(0.6) : ParityTheme.separator,
                              lineWidth: isDropTarget ? 1.5 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: ParityRadius.row))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind.title)
    }

    private var header: some View {
        Button(action: onToggle) {
            HStack(spacing: ParitySpace.s8) {
                Text(kind.title)
                    .font(.parity(.caption, weight: .semibold, scale: interfaceScale))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: ParitySpace.s8)
                if isFolded {
                    if let rollup {
                        Text(rollup)
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    if let meter {
                        SessionRailMeter(fraction: meter)
                            .frame(width: 28, height: 4)
                    }
                }
                if isHovering {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 9 * interfaceScale, weight: .semibold))
                        .foregroundStyle(.tertiaryText)
                        .help(L10n.format("Reorder %@", kind.title))
                        .accessibilityHidden(true)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9 * interfaceScale, weight: .semibold))
                    .foregroundStyle(.tertiaryText)
                    .rotationEffect(.degrees(isFolded ? 0 : 90))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, ParitySpace.s12)
            .frame(height: 34 * interfaceScale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .contextMenu { menu() }
        .onDrag(dragItem)
        .accessibilityLabel(kind.title)
        .accessibilityValue(isFolded ? [L10n.string("Collapsed"), rollup].compactMap { $0 }.joined(separator: ", ")
                                     : L10n.string("Expanded"))
        .accessibilityHint(L10n.string("Option-click folds or opens every card"))
        .modifier(SessionRailMoveActions(title: kind.title, moveUp: moveUp, moveDown: moveDown))
    }
}

private struct SessionRailMoveActions: ViewModifier {
    let title: String
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .accessibilityAction(named: Text(L10n.format("Move %@ up", title))) { moveUp?() }
            .accessibilityAction(named: Text(L10n.format("Move %@ down", title))) { moveDown?() }
    }
}

struct SessionRailMeter: View {
    let fraction: Double
    var tint: Color = ParityTheme.text2

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(ParityTheme.selectedFill)
                Capsule().fill(tint.opacity(0.85))
                    .frame(width: max(2, proxy.size.width * min(max(fraction, 0), 1)))
            }
        }
        .accessibilityHidden(true)
    }
}

struct SessionRailRow<Trailing: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let systemName: String?
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    init(systemName: String?, title: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.systemName = systemName
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: ParitySpace.s8) {
            if let systemName {
                Image(systemName: systemName)
                    .foregroundStyle(.secondaryText)
                    .frame(width: 16 * interfaceScale)
                    .accessibilityHidden(true)
            }
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: ParitySpace.s8)
            trailing()
        }
        .frame(minHeight: 24 * interfaceScale)
    }
}

extension SessionRailRow where Trailing == EmptyView {
    init(systemName: String?, title: String) {
        self.init(systemName: systemName, title: title) { EmptyView() }
    }
}
