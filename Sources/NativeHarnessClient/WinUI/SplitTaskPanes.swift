import Foundation
import UWP
import WinUI

@MainActor
final class SplitTaskPanes {
    struct Drawing: Equatable {
        var split: SplitGroup
        var maximized: UUID?
    }

    let area = SplitAreaView()
    var onFocus: @MainActor (UUID, _ givesKeyboard: Bool) -> Void = { _, _ in }
    var onClose: @MainActor (UUID) -> Void = { _ in }
    var onToggleMaximized: @MainActor (UUID) -> Void = { _ in }
    var drag: TaskDrag?
    var dragPreview: @MainActor (UUID) -> WindowDragPreview? = { _ in nil }
    var makeGuest: @MainActor (PaneGuestID) -> PaneGuest? = { _ in nil }
    private(set) var drawing: Drawing?
    private(set) lazy var current = addSurface()
    private static let keptTasks = 4
    private var surfaces: [TaskSurfacePane] = []
    private var isPaused = false
    private var isEnded = false
    private var frames: [UUID: SplitPaneFrame] = [:]
    private var guests: [PaneGuestID: PaneGuest] = [:]
    private var placed: [UUID: PaneGuest] = [:]
    private let makeSurface: @MainActor () -> TaskSurfacePane
    private let makeHeader: @MainActor () -> TaskHeader

    init(makeSurface: @escaping @MainActor () -> TaskSurfacePane, makeHeader: @escaping @MainActor () -> TaskHeader) {
        self.makeSurface = makeSurface
        self.makeHeader = makeHeader
    }

    var focusedGuest: PaneGuest? { drawing.flatMap { placed[$0.split.focusedPaneID] } }
    var remoteDetails: [RemoteHostDetail] { placed.values.compactMap { ($0 as? RemotePaneGuest)?.detail } }

    var holdsAgent: Bool { placed.values.contains { $0 is AgentPaneGuest } }

    func header(of surface: TaskSurfacePane) -> TaskHeader? {
        frames.values.first { $0.surface === surface }?.header
    }

    var titleInteractive: [FrameworkElement] { frames.values.flatMap(\.titleInteractive) }

    func placeHeaders(in row: SplitTitleRow?) -> Bool {
        let edges = drawing.flatMap { row?.edges(of: $0.split, maximized: $0.maximized) }
        for (id, frame) in frames { frame.titleEdge = edges?[id] }
        return edges != nil
    }

    func dropPanes(in root: UIElement) -> [WindowDropGeometry.Pane] {
        guard let drawing else { return [] }
        return frames.compactMap { id, pane in
            TaskDrag.frame(of: pane.view, in: root).map {
                .init(paneID: id, sessionID: drawing.split.panes.first { $0.id == id }?.sessionID, frame: $0)
            }
        }
    }

    private func dragStart(of paneID: UUID) -> TaskDrag.Start? {
        guard let task = drawing?.split.panes.first(where: { $0.id == paneID })?.sessionID,
              let preview = dragPreview(task) else { return nil }
        return .init(subject: .pane(sessionID: task), preview: preview)
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        for surface in surfaces { surface.setPaused(paused) }
        for frame in frames.values { frame.header.isPaused = paused }
    }

    var isOnScreen = true {
        didSet { if isOnScreen != oldValue { for surface in surfaces { surface.setOnScreen(isOnScreen) } } }
    }

    func windowChanged(isActive: Bool) {
        for surface in surfaces where !surface.isResting { surface.windowChanged(isActive: isActive) }
    }

    func takePages() {
        guard isOnScreen else { return }
        for surface in surfaces where !surface.isResting {
            surface.sidePanel.takePage()
            surface.terminal.takeSize()
        }
    }

    func wouldCoverTyping(in task: SessionRecord.ID) -> Bool {
        surfaces.contains { !$0.isResting && $0.sessionID == task && $0.sidePanel.wouldCoverTyping }
    }

    func end() {
        isEnded = true
        endGuests { _ in true }
        for surface in surfaces { surface.end() }
    }

    func showTask(_ id: SessionRecord.ID) -> TaskSurfacePane {
        if drawing != nil, let staying = surfaces.first(where: { $0.sessionID == id && !$0.isResting }), staying !== current {
            staying.rail.takeSwitch(of: current.rail)
            current = staying
        }
        release()
        _ = current
        let place = Self.place(of: id, among: surfaces.map(\.sessionID), limit: Self.keptTasks)
        let next = place.map { surfaces[$0] } ?? addSurface()
        surfaces.removeAll { $0 === next }
        surfaces.append(next)
        if next !== current { next.rail.takeSwitch(of: current.rail) }
        current = next
        restOthers()
        return current
    }

    static func place(of id: SessionRecord.ID, among tasks: [SessionRecord.ID?], limit: Int) -> Int? {
        tasks.firstIndex(of: id) ?? tasks.firstIndex(of: nil) ?? (tasks.count < limit ? nil : 0)
    }

    func keepPlaces() {
        for surface in surfaces where !surface.isResting { surface.timeline.rememberPlace() }
    }

    func release() {
        guard drawing != nil else { return }
        keepPlaces()
        leaveGuests()
        placed = [:]
        drawing = nil
        area.clear()
        for frame in frames.values { frame.release() }
        frames = [:]
        for surface in surfaces {
            surface.emphasis = .alone
            surface.view.opacity = 1
        }
        restOthers()
    }

    func show(_ next: Drawing, newTask: UIElement) {
        guard next != drawing else { return enterGuests() }
        let split = next.split, before = drawing
        let shown = next.maximized.flatMap { id in split.panes.first { $0.id == id } }
        let panes = shown.map { [$0] } ?? split.panes
        drawing = next
        let taken = assign(panes)
        invite(panes, of: split)
        for (id, surface) in taken {
            surface.emphasis = emphasis(of: id)
            surface.view.opacity = 1
        }
        let wanted: [UUID: UIElement] = Dictionary(uniqueKeysWithValues: panes.compactMap { pane in
            if let surface = taken[pane.id] { return (pane.id, surface.view) }
            if let guest = placed[pane.id] { return (pane.id, guest.view) }
            return pane.isEmpty && pane.id == split.focusedPaneID ? (pane.id, newTask) : nil
        })
        for (id, frame) in frames where frame.surface !== taken[id] || !frame.holds(wanted[id]) { frame.release() }
        frames = frames.filter { id, _ in panes.contains { $0.id == id } }
        var moved: Set<UUID> = []
        for pane in panes {
            let frame = frames[pane.id] ?? makeFrame(pane.id)
            if frame.surface !== taken[pane.id] {
                frame.surface = taken[pane.id]
                moved.insert(pane.id)
            }
            frame.show(.init(isFocused: pane.id == split.focusedPaneID, isMaximized: next.maximized == pane.id,
                             content: frame.surface != nil ? .task : placed[pane.id] != nil ? .guest : .empty))
            frame.place(wanted[pane.id])
        }
        area.show(shown.map(SplitNode.pane) ?? split.root, panes: frames.mapValues(\.view))
        if let focused = taken[split.focusedPaneID] { current = focused }
        enterGuests()
        var later: [Arrival] = []
        for pane in panes {
            guard let id = pane.sessionID, let surface = taken[pane.id],
                  moved.contains(pane.id) || surface.sessionID != id || surface.isResting || before == nil else { continue }
            guard pane.id != split.focusedPaneID else {
                surface.show(id)
                continue
            }
            if surface.sessionID != id { surface.view.opacity = 0 }
            later.append(.init(pane: pane.id, task: id, surface: surface))
        }
        if !later.isEmpty { Task { [weak self] in await self?.showLater(later) } }
    }

    private struct Arrival {
        let pane: UUID
        let task: SessionRecord.ID
        let surface: TaskSurfacePane
    }

    private func showLater(_ arrivals: [Arrival]) async {
        for arrival in arrivals {
            try? await Task.sleep(for: .milliseconds(8))
            guard !isEnded, frames[arrival.pane]?.surface === arrival.surface,
                  drawing?.split.panes.first(where: { $0.id == arrival.pane })?.sessionID == arrival.task else { continue }
            arrival.surface.view.opacity = 1
            arrival.surface.show(arrival.task)
        }
    }

    private func invite(_ panes: [SplitPane], of split: SplitGroup) {
        let kept = Set(split.panes.compactMap(\.guest))
        endGuests { !kept.contains($0) }
        placed = [:]
        for pane in panes {
            guard let id = pane.guest, let guest = guests[id] ?? makeGuest(id) else { continue }
            guests[id] = guest
            placed[pane.id] = guest
        }
        for guest in guests.values where !placed.values.contains(where: { $0 === guest }) { guest.leave() }
    }

    private func enterGuests() {
        for (id, guest) in placed {
            guard let frame = frames[id] else { continue }
            guest.emphasize(emphasis(of: id))
            guest.enter(frame)
        }
        focusedGuest?.chosen()
    }

    private func emphasis(of pane: UUID) -> ComposerCard.Emphasis {
        drawing?.split.focusedPaneID == pane ? .focused : .unfocused
    }

    func leaveGuests() {
        for guest in guests.values { guest.leave() }
    }

    func endGuests(where isOver: (PaneGuestID) -> Bool) {
        for (id, guest) in guests where isOver(id) {
            guest.end()
            guests[id] = nil
            placed = placed.filter { $0.value !== guest }
        }
    }

    private func addSurface() -> TaskSurfacePane {
        let surface = makeSurface()
        if isPaused { surface.setPaused(true) }
        if !isOnScreen { surface.setOnScreen(false) }
        surfaces.append(surface)
        return surface
    }

    private func restOthers() {
        for surface in surfaces where surface !== current { surface.rest() }
    }

    private func assign(_ panes: [SplitPane]) -> [UUID: TaskSurfacePane] {
        _ = current
        var free = surfaces, taken: [UUID: TaskSurfacePane] = [:]
        for pane in panes {
            guard let id = pane.sessionID, let index = free.firstIndex(where: { $0.sessionID == id }) else { continue }
            taken[pane.id] = free.remove(at: index)
        }
        for pane in panes where pane.sessionID != nil && taken[pane.id] == nil {
            taken[pane.id] = free.isEmpty ? addSurface() : free.removeFirst()
        }
        for surface in free { surface.rest() }
        for surface in taken.values where surface.isResting { surface.rail.takeSwitch(of: current.rail) }
        return taken
    }

    private func makeFrame(_ id: UUID) -> SplitPaneFrame {
        let frame = SplitPaneFrame(id: id, header: makeHeader())
        frame.header.isPaused = isPaused
        frame.onFocus = { [weak self] in self?.onFocus(id, $0) }
        frame.onClose = { [weak self] in self?.onClose(id) }
        frame.onToggleMaximized = { [weak self] in self?.onToggleMaximized(id) }
        if let drag { frame.offer(drag) { [weak self] in self?.dragStart(of: id) } }
        frames[id] = frame
        return frame
    }
}
