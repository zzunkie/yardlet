import AppKit
import SwiftUI

enum WindowDragSubject: Equatable {
    case windowTab(WindowItem)
    case pane(sessionID: UUID)
    case panelTab(owner: UUID, tab: String)

    var task: UUID? {
        switch self {
        case let .windowTab(.session(id)): id
        case .windowTab: nil
        case let .pane(id): id
        case let .panelTab(_, tab): TaskSurfaceNavigationProjection.taskID(inTab: tab)
        }
    }

    var isTab: Bool {
        switch self {
        case .windowTab, .panelTab: true
        case .pane: false
        }
    }
}

enum WindowDropTarget: Equatable {
    case windowTabs(index: Int)
    case pane(UUID?, SplitDirection)
    case swapPane(UUID)
    case panelTabs(owner: UUID, index: Int)
}

struct WindowDragPreview: Equatable {
    var title: String
    var systemName: String? = nil
    var harness: HarnessKind? = nil
}

struct WindowDropGeometry {
    struct Strip {
        var frame: CGRect
        var tabs: [CGRect]
        var ids: [AnyHashable] = []

        func id(before index: Int) -> AnyHashable? { ids.indices.contains(index) ? ids[index] : nil }
    }

    struct Pane {
        var paneID: UUID?
        var sessionID: UUID?
        var frame: CGRect
    }

    var windowTabs: Strip?
    var panes: [Pane] = []
    var panelStrips: [UUID: Strip] = [:]

    func target(for subject: WindowDragSubject, at point: CGPoint) -> WindowDropTarget? {
        if let strip = windowTabs, strip.frame.contains(point) {
            switch subject {
            case .windowTab, .pane:
                return .windowTabs(index: Self.index(at: point.x, in: strip))
            case .panelTab:
                return subject.task.map { _ in .windowTabs(index: Self.index(at: point.x, in: strip)) }
            }
        }
        if case let .panelTab(owner, _) = subject {
            if let strip = panelStrips[owner], strip.frame.contains(point) {
                return .panelTabs(owner: owner, index: Self.index(at: point.x, in: strip))
            }
            if panelStrips.values.contains(where: { $0.frame.contains(point) }) { return nil }
        }
        guard let task = subject.task,
              let pane = panes.first(where: { $0.frame.contains(point) }),
              pane.sessionID != task else { return nil }
        let local = CGPoint(x: point.x - pane.frame.minX, y: point.y - pane.frame.minY)
        if case .pane = subject, let paneID = pane.paneID, Self.isMiddle(local, of: pane.frame.size) {
            return .swapPane(paneID)
        }
        return .pane(pane.paneID, PaneDropEdge.edge(for: local, in: pane.frame.size))
    }

    static func isMiddle(_ point: CGPoint, of size: CGSize) -> Bool {
        let x = point.x / max(size.width, 1), y = point.y / max(size.height, 1)
        return (0.25...0.75).contains(x) && (1.0 / 3...2.0 / 3).contains(y)
    }

    static func index(at x: CGFloat, in strip: Strip) -> Int {
        strip.tabs.firstIndex { x < $0.midX } ?? strip.tabs.count
    }
}

@MainActor
final class WindowStripFrames<Tab: Hashable> {
    private(set) var strip: CGRect = .zero
    private var tabs: [Tab: CGRect] = [:]

    func placeStrip(at frame: CGRect) -> Bool {
        guard strip != frame else { return false }
        strip = frame
        return true
    }

    func place(_ tab: Tab, at frame: CGRect) -> Bool {
        guard tabs[tab] != frame else { return false }
        tabs[tab] = frame
        return true
    }

    func frame(of tab: Tab) -> CGRect? { tabs[tab] }

    func frames(of listed: [Tab]) -> [CGRect] { listed.compactMap { tabs[$0] } }

    func dropStrip(listing listed: [Tab]) -> WindowDropGeometry.Strip? {
        let placed = frames(of: listed)
        guard placed.count == listed.count else { return nil }
        return WindowDropGeometry.Strip(frame: strip, tabs: placed, ids: listed.map { AnyHashable($0) })
    }
}

@MainActor
@Observable
final class WindowDragState {
    private(set) var subject: WindowDragSubject?
    private(set) var preview: WindowDragPreview?
    private(set) var start: CGPoint = .zero
    private(set) var location: CGPoint = .zero
    private(set) var target: WindowDropTarget?

    @ObservationIgnored var geometry = WindowDropGeometry()
    @ObservationIgnored var perform: (WindowDragSubject, WindowDropTarget) -> Void = { _, _ in }
    @ObservationIgnored private var cancelled: WindowDragSubject?
    @ObservationIgnored private var escapeMonitor: Any?

    func move(_ subject: WindowDragSubject, preview: WindowDragPreview, from start: CGPoint, to point: CGPoint) {
        guard cancelled != subject else { return }
        if self.subject != subject {
            self.subject = subject
            self.preview = preview
            self.start = start
            watchEscape()
        }
        location = point
        let target = geometry.target(for: subject, at: point)
        if self.target != target { self.target = target }
    }

    func end(_ subject: WindowDragSubject, at point: CGPoint) {
        if cancelled == subject { cancelled = nil }
        guard self.subject == subject else { return }
        let target = geometry.target(for: subject, at: point)
        cancel()
        if let target { perform(subject, target) }
    }

    func cancel() {
        subject = nil
        preview = nil
        target = nil
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }

    func release(_ subject: WindowDragSubject) {
        if cancelled == subject { cancelled = nil }
        if self.subject == subject { cancel() }
    }

    private func watchEscape() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard MacShortcut.cancelDrag.matches(MacShortcutEvent(event)), let self, let subject = self.subject else { return event }
            self.cancelled = subject
            self.cancel()
            return nil
        }
    }

    var slidesInStrip: Bool {
        switch (subject, target) {
        case (.windowTab?, .windowTabs?): true
        case let (.panelTab(owner, _)?, .panelTabs(target, _)?): owner == target
        default: false
        }
    }

    func slide(index: Int, dragged from: Int?, gap: Int?, width: CGFloat, tabs: [CGRect]) -> CGFloat {
        guard let from else { return 0 }
        if index == from {
            guard gap != nil, tabs.indices.contains(from), let first = tabs.first, let last = tabs.last else { return 0 }
            let low = first.minX - tabs[from].minX, high = last.maxX - tabs[from].maxX
            return min(max(location.x - start.x, low), high)
        }
        guard let gap else { return 0 }
        if from < gap, index > from, index < gap { return -width }
        if gap <= from, index >= gap, index < from { return width }
        return 0
    }

    @ObservationIgnored private var windowTabStrips: [(token: UUID, strip: WindowDropGeometry.Strip)] = []
    @ObservationIgnored private var paneEntries: [(token: UUID, pane: WindowDropGeometry.Pane)] = []
    @ObservationIgnored private var panelStripEntries: [(token: UUID, owner: UUID, strip: WindowDropGeometry.Strip)] = []

    func setWindowTabs(_ strip: WindowDropGeometry.Strip, token: UUID) {
        windowTabStrips.removeAll { $0.token == token }
        windowTabStrips.append((token, strip))
        geometry.windowTabs = strip
    }

    func removeWindowTabs(token: UUID) {
        windowTabStrips.removeAll { $0.token == token }
        geometry.windowTabs = windowTabStrips.last?.strip
    }

    func setPane(_ pane: WindowDropGeometry.Pane, token: UUID) {
        paneEntries.removeAll { $0.token == token }
        paneEntries.append((token, pane))
        updatePanes()
    }

    func removePane(token: UUID) {
        paneEntries.removeAll { $0.token == token }
        updatePanes()
    }

    func setPanelStrip(_ strip: WindowDropGeometry.Strip, owner: UUID, token: UUID) {
        panelStripEntries.removeAll { $0.token == token }
        panelStripEntries.append((token, owner, strip))
        geometry.panelStrips[owner] = strip
    }

    func removePanelStrip(owner: UUID, token: UUID) {
        panelStripEntries.removeAll { $0.token == token }
        geometry.panelStrips[owner] = panelStripEntries.last { $0.owner == owner }?.strip
    }

    private func updatePanes() {
        var seen = Set<UUID?>()
        geometry.panes = paneEntries.reversed().compactMap { entry in
            seen.insert(entry.pane.paneID).inserted ? entry.pane : nil
        }
    }
}

private struct WindowDragKey: EnvironmentKey {
    static let defaultValue: WindowDragState? = nil
}

extension EnvironmentValues {
    var windowDrag: WindowDragState? {
        get { self[WindowDragKey.self] }
        set { self[WindowDragKey.self] = newValue }
    }
}

enum PaneDropEdge {
    static func edge(for location: CGPoint, in size: CGSize) -> SplitDirection {
        guard size.width > 0, size.height > 0 else { return .right }
        let x = location.x / size.width
        let y = location.y / size.height
        let distances: [(SplitDirection, CGFloat)] = [(.left, x), (.right, 1 - x), (.up, y), (.down, 1 - y)]
        return distances.min { $0.1 < $1.1 }?.0 ?? .right
    }
}

struct WindowDraggable: ViewModifier {
    let subject: WindowDragSubject
    let preview: WindowDragPreview
    @Environment(\.windowDrag) private var drag
    @GestureState private var isDragging = false

    func body(content: Content) -> some View {
        if let drag {
            content
                .background { if subject.isTab { WindowMoveExclusion() } }
                .opacity(drag.subject == subject && !drag.slidesInStrip ? 0.45 : 1)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4, coordinateSpace: .global)
                        .updating($isDragging) { _, state, _ in state = true }
                        .onChanged { value in
                            drag.move(subject, preview: preview, from: value.startLocation, to: value.location)
                        }
                        .onEnded { value in drag.end(subject, at: value.location) }
                )
                .onChange(of: isDragging) { _, dragging in
                    if !dragging { drag.release(subject) }
                }
        } else {
            content
        }
    }
}

extension View {
    func windowDraggable(_ subject: WindowDragSubject, preview: WindowDragPreview) -> some View {
        modifier(WindowDraggable(subject: subject, preview: preview))
    }

    @ViewBuilder
    func windowDraggable(_ subject: WindowDragSubject?, preview: WindowDragPreview?) -> some View {
        if let subject, let preview {
            modifier(WindowDraggable(subject: subject, preview: preview))
        } else {
            self
        }
    }
}

struct TabDragHandle: View {
    var body: some View {
        Button {} label: { Color.clear.contentShape(Rectangle()) }
            .buttonStyle(TabDragHandleStyle())
            .focusable(false)
            .accessibilityHidden(true)
    }
}

private struct TabDragHandleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

struct WindowMoveExclusion: View {
    @State private var frame: CGRect = .zero

    var body: some View {
        WindowMoveExclusionRepresentable(frame: frame)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if frame != $0 { frame = $0 } }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct WindowMoveExclusionRepresentable: NSViewRepresentable {
    var frame: CGRect

    func makeNSView(context: Context) -> WindowMoveExclusionView { WindowMoveExclusionView() }
    func updateNSView(_ nsView: WindowMoveExclusionView, context: Context) { nsView.trackAfterUpdate() }
}

final class WindowMoveExclusionView: NSView {
    static var pointerLocation: (NSWindow) -> NSPoint? = { window in
        guard window.isVisible, !window.isMiniaturized, window.attachedSheet == nil else { return nil }
        return window.mouseLocationOutsideOfEventStream
    }

    static var isWindowUnderPointer: (NSWindow) -> Bool = { window in
        NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    private var held: NSWindow?
    private var tracked: (rect: NSRect, isInside: Bool)?
    private var isTrackPending = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        track()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        track()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        track()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        track()
    }

    func trackAfterUpdate() {
        guard !isTrackPending else { return }
        isTrackPending = true
        DispatchQueue.main.async { [weak self] in
            self?.isTrackPending = false
            self?.track()
        }
    }

    func track() {
        let shown = bounds.intersection(visibleRect)
        guard let window, !shown.isEmpty, !isHiddenOrHasHiddenAncestor else {
            trackingAreas.forEach(removeTrackingArea)
            tracked = nil
            return hold(nil)
        }
        let isInside = Self.pointerLocation(window).map { shown.contains(convert($0, from: nil)) } == true
            && Self.isWindowUnderPointer(window)
        let rect = convert(shown, to: nil)
        if tracked?.rect != rect || tracked?.isInside != isInside {
            trackingAreas.forEach(removeTrackingArea)
            var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways]
            if isInside { options.insert(.assumeInside) }
            addTrackingArea(NSTrackingArea(rect: shown, options: options, owner: self))
            tracked = (rect, isInside)
        }
        hold(isInside ? window : nil)
    }

    override func mouseEntered(with event: NSEvent) {
        tracked?.isInside = true
        hold(window)
    }

    override func mouseExited(with event: NSEvent) {
        tracked?.isInside = false
        hold(nil)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        hold(nil)
        super.viewWillMove(toWindow: newWindow)
    }

    private func hold(_ window: NSWindow?) {
        guard window !== held else { return }
        if let held { WindowMoveHolds.release(held) }
        held = window
        if let window { WindowMoveHolds.take(window) }
    }
}

@MainActor
enum WindowMoveHolds {
    private static var holds: [ObjectIdentifier: (count: Int, wasMovable: Bool)] = [:]

    static func take(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        if let hold = holds[id] {
            holds[id] = (hold.count + 1, hold.wasMovable)
        } else {
            holds[id] = (1, window.isMovable)
            window.isMovable = false
        }
    }

    static func release(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard let hold = holds[id] else { return }
        if hold.count > 1 {
            holds[id] = (hold.count - 1, hold.wasMovable)
        } else {
            holds[id] = nil
            window.isMovable = hold.wasMovable
        }
    }
}

struct TaskDropOnStrip: DropDelegate {
    let strip: () -> CGRect
    let tabs: () -> [CGRect]
    @Binding var index: Int?
    let onDrop: (UUID, Int) -> Void

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.yardletTaskReference]) }

    func dropEntered(info: DropInfo) { index = gap(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        index = gap(info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { index = nil }

    func performDrop(info: DropInfo) -> Bool {
        let at = gap(info)
        index = nil
        guard let provider = info.itemProviders(for: [.yardletTaskReference]).first else { return false }
        Task { @MainActor in
            let sessionID: UUID? = await withCheckedContinuation { continuation in
                _ = provider.loadTransferable(type: TaskDragItem.self) { result in
                    continuation.resume(returning: try? result.get().sessionID)
                }
            }
            if let sessionID { onDrop(sessionID, at) }
        }
        return true
    }

    private func gap(_ info: DropInfo) -> Int {
        let frame = strip()
        return WindowDropGeometry.index(at: frame.minX + info.location.x,
                                        in: WindowDropGeometry.Strip(frame: frame, tabs: tabs()))
    }
}

struct TabInsertionMark: View {
    var height: CGFloat = 22

    var body: some View {
        Capsule()
            .fill(ParityTheme.accent)
            .frame(width: 2.5, height: height)
            .accessibilityHidden(true)
    }
}

struct PaneDropHighlight: View {
    let edge: SplitDirection?
    let size: CGSize

    var body: some View {
        let horizontal = edge?.axis == .horizontal
        let alignment: Alignment = switch edge {
        case .left: .leading
        case .right: .trailing
        case .up: .top
        case .down: .bottom
        case nil: .center
        }
        RoundedRectangle(cornerRadius: 6)
            .fill(ParityTheme.accent.opacity(0.12))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(ParityTheme.accent.opacity(0.6), lineWidth: 1.5) }
            .frame(
                width: edge != nil && horizontal ? size.width / 2 : size.width,
                height: edge != nil && !horizontal ? size.height / 2 : size.height
            )
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .animation(.easeOut(duration: 0.12), value: edge)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct WindowDragPreviewLayer: View {
    let drag: WindowDragState

    var body: some View {
        GeometryReader { proxy in
            if drag.subject != nil, !drag.slidesInStrip, let preview = drag.preview {
                let origin = proxy.frame(in: .global).origin
                HStack(spacing: 7) {
                    if let harness = preview.harness {
                        HarnessIdentityIcon(harness: harness, size: 14)
                    } else if let systemName = preview.systemName {
                        Image(systemName: systemName).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    }
                    Text(preview.title)
                        .font(.system(size: 12.5))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .frame(maxWidth: 260)
                .fixedSize()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(ParityTheme.separator) }
                .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
                .position(x: drag.location.x - origin.x + 12, y: drag.location.y - origin.y + 18)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
