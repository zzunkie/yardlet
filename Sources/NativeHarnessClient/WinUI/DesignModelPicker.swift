import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class DesignModelPicker {
    let flyout = Flyout()
    var chip: @MainActor () -> Button? = { nil }
    var prepare: @MainActor (_ hasChoices: Bool) async -> Void = { _ in }
    var redraw: @MainActor () -> Void = {}
    var onHarness: @MainActor (HarnessKind) -> Void = { _ in }
    var onPick: @MainActor (_ id: String, _ value: String, _ apply: ComposerApplyPath) -> Void = { _, _, _ in }
    private static let answerTime: Swift.Duration = .seconds(3)
    private let source: DesignModelPickerSource
    private let holder = Grid()
    private(set) var harness: HarnessKind
    private var slot: ComposerModelSlot
    private var panel: DesignModelPickerPanel?
    private var recents: [ModelPickerCombination] = []
    private var isLoading = false
    private var loads = 0
    private var pending: String?
    private var waiting: Task<Void, Never>?
    private var showsKeyboard = false

    init(_ slot: ComposerModelSlot, harness: HarnessKind, source: DesignModelPickerSource) {
        self.slot = slot
        self.harness = harness
        self.source = source
        InterfaceFonts.shared.fill(flyout, with: holder) { [weak self] in self?.widest ?? ScaledLength.widestFlyout }
        holder.loaded.addHandler { sender, _ in
            if let holder = sender as? Grid {
                DesignMenus.dress(above: holder, corners: Double(DesignMenuPanelMetrics.radius), padding: DesignParts.even(0))
            }
        }
        holder.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            self.showsKeyboard = true
            self.panel?.take(args)
        }
        flyout.opening.addHandler { [weak self] _, _ in self?.open() }
        flyout.opened.addHandler { [weak self] _, _ in self?.opened() }
        flyout.closed.addHandler { [weak self] _, _ in self?.close() }
    }

    func show(_ next: ComposerModelSlot?, harness: HarnessKind?) {
        guard let next, let harness else {
            if flyout.isOpen { try? flyout.hide() }
            return
        }
        let isSwitched = source.isSwitched(from: self.harness, to: harness)
        if isSwitched || next.menu.effort?.currentValue != slot.menu.effort?.currentValue { forgetPending() }
        slot = next
        self.harness = harness
        guard isSwitched else { return render() }
        onHarness(harness)
        guard panel != nil else { return }
        recents = source.recents()
        if hasChoices { render() } else { load() }
    }

    private var widest: Double {
        WindowsDesignPickerRoom.widest(in: chip()?.xamlRoot.map { Double($0.size.width) } ?? 0)
    }

    private var layout: ModelPickerLayout {
        source.layout(of: slot, harness: harness, isLoading: isLoading, recents: recents)
    }

    private func room(hasHarnesses: Bool) -> WindowsDesignPickerRoom {
        let scale = InterfaceScale.shared.value, chip = chip()
        let size = chip?.xamlRoot?.size ?? Size(width: 0, height: 0)
        let corner = try? chip?.transformToVisual(nil)?.transformPoint(Point(x: 0, y: 0))
        let top = Double(corner?.y ?? size.height), height = (chip?.actualHeight ?? 0) * scale
        return WindowsDesignPickerRoom(window: CGSize(width: Double(size.width), height: Double(size.height)),
                                       chip: top...(top + max(0, height)), scale: scale,
                                       text: TextScale.shared.value.ratio(DesignParts.wordSize), hasHarnesses: hasHarnesses)
    }

    private func open() {
        showsKeyboard = chip()?.focusState != .pointer
        forgetPending()
        recents = source.recents()
        isLoading = !hasChoices
        let layout = layout
        var manage: (@MainActor () -> Void)?
        if let manageHarnesses = source.manageHarnesses {
            manage = { [weak self] in
                self?.leave()
                manageHarnesses()
            }
        }
        let panel = DesignModelPickerPanel(room: room(hasHarnesses: layout.showsHarnesses), layout: layout, manage: manage)
        panel.onRecent = { [weak self] in self?.apply($0) }
        panel.onHarness = { [weak self] in self?.choose($0) }
        panel.onModel = { [weak self] in self?.pickModel($0) }
        panel.onStepEffort = { [weak self] in self?.stepEffort(by: $0) }
        panel.onRetry = { [weak self] in self?.load() }
        panel.foot.onEffort = { [weak self] in self?.pickEffort($0) == true }
        panel.foot.onSpeed = { [weak self] in self?.pickSpeed($0) == true }
        self.panel = panel
        holder.children.clear()
        holder.children.append(panel.view)
        render()
        load()
    }

    private func opened() {
        panel?.appear()
        panel?.settle()
        land()
    }

    private func close() {
        loads += 1
        isLoading = false
        forgetPending()
        panel?.leave()
        panel = nil
        holder.children.clear()
    }

    private func leave() { try? flyout.hide() }

    private func land() {
        guard flyout.isOpen, !WindowKeyboard.waits(for: holder, { [weak self] in self?.land() }) else { return }
        panel?.land(showsKeyboard ? .keyboard : .programmatic)
    }

    private func render() {
        guard let panel else { return }
        let layout = layout, hadKeyboard = panel.hasKeyboard
        panel.note.show(source.isNewTask ? nil : source.switching()?.note)
        panel.show(layout, effort: pending ?? layout.effort?.current,
                   account: source.account { [weak self] in self?.leave() })
        if hadKeyboard, !panel.hasKeyboard || panel.standsBesideItsPlace { land() }
    }

    private var hasChoices: Bool { slot.menu.canChoose && !slot.menu.isEmpty }

    private func load() {
        loads += 1
        let load = loads, hasChoices = hasChoices
        isLoading = !hasChoices
        render()
        Task { [weak self, prepare] in
            await prepare(hasChoices)
            await Task.yield()
            guard let self, load == self.loads, self.panel != nil else { return }
            self.redraw()
            self.isLoading = false
            self.render()
        }
    }

    private func choose(_ next: HarnessKind) {
        if !source.isNewTask, let switching = source.switching() {
            panel?.clearSearch()
            guard switching.choices.blocks(next) else { return switching.choose(next) }
            guard let fix = switching.fix else { return }
            leave()
            return fix(next)
        }
        guard source.chooseHarness(next) else { return }
        forgetPending()
        switched(to: next)
    }

    private func apply(_ recent: ModelPickerCombination) {
        forgetPending()
        guard source.applyRecent(recent, slot) else { return redraw() }
        switched(to: recent.harness)
    }

    private func switched(to next: HarnessKind) {
        panel?.clearSearch()
        onHarness(next)
        redraw()
        load()
    }

    private func pickModel(_ value: String) {
        guard let models = layout.models, value != models.current else { return }
        onPick(models.selectorID, value, slot.apply)
    }

    private func stepEffort(by offset: Int) {
        guard let effort = layout.effort,
              let value = ModelPickerLayout.step(effort, from: pending, by: offset) else { return }
        _ = pickEffort(value)
        render()
    }

    private func pickEffort(_ value: String) -> Bool {
        guard panel?.takesPress == true, let effort = layout.effort else { return false }
        guard value != pending ?? effort.current else { return true }
        forgetPending()
        pending = value
        waiting = Task { [weak self] in
            try? await Task.sleep(for: Self.answerTime)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.render()
        }
        onPick(effort.selectorID, value, slot.apply)
        return true
    }

    private func pickSpeed(_ value: String) -> Bool {
        guard panel?.takesPress == true, let speed = layout.speed else { return false }
        if value != speed.current { onPick(speed.selectorID, value, slot.apply) }
        return true
    }

    private func forgetPending() {
        waiting?.cancel()
        waiting = nil
        pending = nil
    }
}
