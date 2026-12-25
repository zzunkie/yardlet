import SwiftUI

@MainActor
@Observable
final class SidebarNesting {
    private(set) var menuLayout = SidebarProjection.Layout()
    @ObservationIgnored private(set) var layout = SidebarProjection.Layout()
    @ObservationIgnored private var isUpdatingMenus = false
    @ObservationIgnored var nest: (UUID, UUID?) -> Void = { _, _ in }

    func list(_ layout: SidebarProjection.Layout) {
        guard self.layout != layout else { return }
        self.layout = layout
        guard !isUpdatingMenus else { return }
        isUpdatingMenus = true
        DispatchQueue.main.async { [self] in
            isUpdatingMenus = false
            if menuLayout != self.layout { menuLayout = self.layout }
        }
    }

    private(set) static var draggedTaskID: UUID?

    static func dragging(_ taskID: UUID) -> TaskDragItem {
        draggedTaskID = taskID
        return TaskDragItem(sessionID: taskID)
    }
}

struct SidebarNestingFeed: NSViewRepresentable {
    let nesting: SidebarNesting
    let layout: SidebarProjection.Layout
    let nest: (UUID, UUID?) -> Void

    func makeNSView(context: Context) -> NSView { PassthroughView() }

    func updateNSView(_ view: NSView, context: Context) {
        nesting.nest = nest
        nesting.list(layout)
    }

    private final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

struct SidebarNestMenuItems: View {
    let taskID: UUID
    let nesting: SidebarNesting

    var body: some View {
        let options = TaskNesting.options(for: taskID, in: nesting.menuLayout)
        if let levelUp = options.levelUp {
            Button(L10n.string("Move up one level")) { nesting.nest(taskID, levelUp) }
        }
        if options.isNested {
            Button(L10n.string("Detach to top level")) { nesting.nest(taskID, nil) }
        }
        if !options.parents.isEmpty {
            Menu(L10n.string("Move under task")) {
                ForEach(options.parents) { parent in
                    Button(parent.title) { nesting.nest(taskID, parent.id) }
                }
            }
        }
    }
}

struct SidebarRowDrop: DropDelegate {
    let target: UUID
    let rowHeight: CGFloat
    let nesting: SidebarNesting
    @Binding var place: TaskNesting.Drop?

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.yardletTaskReference]) }

    func dropEntered(info: DropInfo) { show(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: show(info) == nil ? .forbidden : .move)
    }

    func dropExited(info: DropInfo) { place = nil }

    func performDrop(info: DropInfo) -> Bool {
        let drop = TaskNesting.drop(at: info.location.y, height: rowHeight)
        place = nil
        guard let provider = info.itemProviders(for: [.yardletTaskReference]).first else { return false }
        let nesting = nesting, target = target
        Task { @MainActor in
            let taskID: UUID? = await withCheckedContinuation { continuation in
                _ = provider.loadTransferable(type: TaskDragItem.self) { result in
                    continuation.resume(returning: try? result.get().sessionID)
                }
            }
            if let taskID, let parent = TaskNesting.parent(of: taskID, dropped: drop, on: target, in: nesting.layout) {
                nesting.nest(taskID, parent)
            }
        }
        return true
    }

    @discardableResult
    private func show(_ info: DropInfo) -> TaskNesting.Drop? {
        let drop = TaskNesting.drop(at: info.location.y, height: rowHeight)
        let shown = SidebarNesting.draggedTaskID.flatMap {
            TaskNesting.parent(of: $0, dropped: drop, on: target, in: nesting.layout)
        } == nil ? nil : drop
        if place != shown { place = shown }
        return shown
    }
}

struct SidebarNestDropMark: View {
    let place: TaskNesting.Drop
    let depth: Int

    var body: some View {
        switch place {
        case .under:
            SidebarMetrics.rowShape()
                .fill(ParityTheme.accent.opacity(0.12))
                .overlay { SidebarMetrics.rowShape().strokeBorder(ParityTheme.accent.opacity(0.6), lineWidth: 1.5) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        case .above, .below:
            Capsule()
                .fill(ParityTheme.accent)
                .frame(height: 2.5)
                .padding(.leading, SidebarRowLeading<EmptyView>.indent(nestingDepth: depth) + SidebarMetrics.gutterWidth / 4)
                .padding(.trailing, 4)
                .frame(maxHeight: .infinity, alignment: place == .above ? .top : .bottom)
                .offset(y: place == .above ? -1.75 : 1.75)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
