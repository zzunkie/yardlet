import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ComposerOptionChips {
    var choose: (_ id: String, _ value: String, _ apply: ComposerApplyPath) -> Void = { _, _, _ in }
    var prepareModels: ((_ hasChoices: Bool) async -> Void)?
    var prepare: () async -> Void = {}
    var turnOffPlanMode: (() -> Void)?
    var insertSkill: (@MainActor (CodexSkillSummary) -> Void)?
    var manageSkills: (@MainActor () -> Void)?
    var redraw: () -> Void = {}
    var host: () -> FrameworkElement? = { nil }
    var confirm: ((ComposerPermissionSlot.Confirmation, @escaping @MainActor () -> Void) -> Void)?

    private struct Opening {
        static let life: Swift.Duration = .seconds(2)
        var key: String
        var until: ContinuousClock.Instant
    }

    private var isPreparing = false
    private var waitFlyout: ComposerWaitFlyout?
    private var waitingKey: String?
    private var opening: Opening?
    private var startsAtModels = false
    private var openModel: ((_ atModels: Bool) -> Void)?
    private var picker: ComposerModelPicker?
    private var designPicker: DesignModelPicker?
    private var modelIcon: ImageIcon?
    private var menus: [FlyoutBase] = []
    private var redrawsAfterMenu = false
    private var drawn: [String: Button] = [:]
    private var focused: (key: String, promise: KeyboardPromise)?
    private var visit = 0
    private var question: ContentDialog?

    var namesModelKey = false {
        didSet {
            guard namesModelKey, !oldValue else { return }
            WindowsShortcutPreferences.follow { [weak self] in
                self?.nameModel(self?.drawn["model"])
                return self != nil
            }
        }
    }

    enum Place { case settings, schedule, task, newTask }

    var place = Place.settings
    var modelSource = DesignModelPickerSource()
    private var showsDesignChip: Bool { ComposerLook.shown.isDesign && place != .settings }
    private var showsDesignPicker: Bool { showsDesignChip && NewDesign.shows(.modelPicker) }
    private(set) var modelLabel: ComposerParts.ControlLabel?
    private var modelWords: ComposerModelWords?
    var relabeled: (() -> Void)?

    @discardableResult
    func leaveTask() -> Bool {
        let wasPreparing = isPreparing
        visit += 1
        isPreparing = false
        waitingKey = nil
        opening = nil
        startsAtModels = false
        closeMenus()
        try? question?.hide()
        return wasPreparing
    }

    func showInPicker(_ options: ComposerSessionOptions?) {
        let flyout: Flyout, slot: ComposerModelSlot?
        if let designPicker {
            slot = options.flatMap(modelSlot)
            designPicker.show(slot, harness: options?.input.harness)
            flyout = designPicker.flyout
        } else if let picker {
            slot = options?.model
            picker.show(slot)
            flyout = picker.flyout
        } else {
            return
        }
        guard flyout.isOpen, let menu = slot?.menu, let label = modelLabel else { return }
        let words = self.words(menu)
        guard words != modelWords else { return }
        modelWords = words
        label.title.text = words.title
        label.showDetail(words.detail)
        label.title.maxWidth = label.titleLimit
        if let chip = drawn["model"] { ComposerParts.showValue(words.value, of: chip) }
        relabeled?()
    }

    func forgetKeyboard() { focused = nil }

    func holdsForMenu(_ options: ComposerSessionOptions?) -> Bool {
        showInPicker(options)
        guard menus.contains(where: \.isOpen) else {
            menus = []
            if let key = drawn.first(where: { $0.value.focusState != .unfocused })?.key {
                focused = (key, WindowKeyboard.promise())
            } else if !WindowKeyboard.holds(focused?.promise) {
                focused = nil
            }
            return false
        }
        redrawsAfterMenu = true
        return true
    }

    func hold(for menu: FlyoutBase?) {
        guard let menu else { return }
        menus.append(menu)
        menu.closed.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.menuClosed() }
        }
    }

    var hasOpenMenu: Bool { menus.contains(where: \.isOpen) }

    private func closeMenus() {
        for menu in menus where menu.isOpen { try? menu.hide() }
    }

    private func menuClosed() {
        guard redrawsAfterMenu, !menus.contains(where: \.isOpen) else { return }
        redrawsAfterMenu = false
        redraw()
    }

    func leading(_ options: ComposerSessionOptions) -> [UIElement] {
        var controls: [UIElement] = [modeControl(options), permissionControl(options), skillsControl(options)].compactMap { $0 }
        if options.isLoadingSettings || isPreparing {
            let ring = ProgressRing()
            ring.isActive = true
            ring.minWidth = 0
            ring.minHeight = 0
            ring.width = 14
            ring.height = 14
            ring.margin = Thickness(left: 7, top: 0, right: 7, bottom: 0)
            ring.verticalAlignment = .center
            try? AutomationProperties.setName(ring, L10n.string("Loading"))
            controls.append(ring)
        }
        if let error = options.settingsError {
            let mark = ComposerParts.glyph(ComposerParts.Glyph.warning, size: 12, color: ComposerParts.orange)
            try? ToolTipService.setToolTip(mark, error)
            try? AutomationProperties.setName(mark, error)
            controls.append(mark)
        }
        return controls
    }

    func modeControl(_ options: ComposerSessionOptions) -> Button? {
        switch options.mode {
        case .planIndicator?:
            guard let turnOffPlanMode else { return nil }
            let indicator = ComposerParts.control(title: L10n.string("Plan mode indicator"),
                                                  glyph: ComposerParts.Glyph.plan)
            HoverHint.show(L10n.string("Turn plan mode off"), on: indicator)
            indicator.click.addHandler { _, _ in turnOffPlanMode() }
            if let mark = (indicator.content as? StackPanel)?.children.getAt(0) as? FontIcon {
                indicator.pointerEntered.addHandler { _, _ in mark.glyph = ComposerParts.Glyph.remove }
                indicator.pointerExited.addHandler { _, _ in mark.glyph = ComposerParts.Glyph.plan }
                indicator.gotFocus.addHandler { sender, _ in
                    guard (sender as? Button)?.focusState == .keyboard else { return }
                    mark.glyph = ComposerParts.Glyph.remove
                }
                indicator.lostFocus.addHandler { _, _ in mark.glyph = ComposerParts.Glyph.plan }
            }
            return indicator
        case let .selector(selector, canChoose, apply)?:
            let title = ProviderCapabilityAccessibility.selectedChoiceName(for: selector)
            let control = ComposerParts.control(title: title, chevron: true, name: selector.name)
            try? ToolTipService.setToolTip(control, selector.name)
            attach(key: "mode", to: control, canChoose: canChoose) { [weak self] in
                self?.flyout(ComposerChoicesFlyout(selector, canChoose: canChoose), apply: apply)
            }
            return control
        case nil:
            return nil
        }
    }

    func permissionControl(_ options: ComposerSessionOptions) -> Button? {
        guard let permission = options.permission else { return nil }
        let tint = permission.isElevated ? ComposerParts.orange : WindowsTheme.secondaryText
        let control = ComposerParts.control(title: permission.title,
                                            glyph: ComposerParts.Glyph.shield,
                                            chevron: true, tint: tint, name: L10n.string("Permissions"))
        HoverHint.show(permission.help ?? permission.accessibilityHint, on: control)
        attach(key: "permission", to: control, canChoose: !permission.preparesBeforeOpening) { [weak self] in
            self?.flyout(ComposerChoicesFlyout(permission), apply: permission.apply, confirmations: permission.confirmations)
        }
        return control
    }

    private func skillsControl(_ options: ComposerSessionOptions) -> Button? {
        guard let skills = options.skills?.skills, let insertSkill else { return nil }
        let control = ComposerParts.control(title: L10n.string("Skills"), glyph: ComposerParts.Glyph.skill, chevron: true)
        HoverHint.show(L10n.string("Insert skill"), on: control)
        attach(key: "skills", to: control, canChoose: true) { [manageSkills] in
            let menu = DesignMenus.menu(of: .composer)
            for skill in skills {
                menu.items.append(ComposerParts.menuItem(skill.displayName) { insertSkill(skill) })
            }
            if let manageSkills {
                if !skills.isEmpty { menu.items.append(MenuFlyoutSeparator()) }
                menu.items.append(ComposerParts.menuItem(L10n.string("Manage skills…"), action: manageSkills))
            }
            return menu
        }
        return control
    }

    func trailing(_ options: ComposerSessionOptions) -> [UIElement] {
        openModel = nil
        picker = nil
        designPicker = nil
        modelIcon = nil
        modelLabel = nil
        guard let slot = modelSlot(options) else { return [] }
        let menu = slot.menu
        let words = self.words(menu)
        let control = modelControl(words, harness: options.input.harness)
        modelWords = words
        nameModel(control)
        let canChoose = menu.canChoose && !menu.isEmpty || showsDesignPicker
        attach(key: "model", to: control, canChoose: canChoose) { [weak self] in
            guard let self else { return nil }
            return self.showsDesignPicker ? self.designModelPicker(slot, harness: options.input.harness)
                : self.modelPicker(slot) { [weak self] in self?.drawn["model"] }
        }
        openModel = { [weak self] atModels in
            guard let self, control.isEnabled else { return }
            self.startsAtModels = atModels
            if let flyout = control.flyout {
                try? flyout.showAt(control)
            } else {
                self.wait(for: "model", at: control)
            }
        }
        return [control]
    }

    private func modelSlot(_ options: ComposerSessionOptions) -> ComposerModelSlot? {
        guard showsDesignPicker, modelSource.isNewTask || modelSource.switching() != nil else { return options.model }
        return options.model ?? ComposerModelSlot(menu: ComposerModelMenu(canChoose: false), apply: .providerOption)
    }

    private func words(_ menu: ComposerModelMenu) -> ComposerModelWords {
        ComposerModelWords(menu, isDesign: showsDesignChip, isNewTask: place == .newTask)
    }

    private func modelControl(_ words: ComposerModelWords, harness: HarnessKind) -> Button {
        let name = L10n.string("Model")
        guard showsDesignChip else {
            return ComposerParts.control(title: words.title, detail: words.detail, chevron: true, name: name) { self.modelLabel = $0 }
        }
        let showsIcon = place == .task || place == .schedule || showsDesignPicker && modelSource.isNewTask
        let icon = showsIcon ? HarnessIcon.element(for: harness, size: Double(DesignComposerMetrics.chipIcon)) : nil
        modelIcon = icon
        let control = ComposerParts.control(title: words.title, detail: words.detail, chevron: true, tint: WindowsTheme.text,
                                            name: name, look: .model(.shown), icon: icon,
                                            chevronTint: WindowsTheme.secondaryText) { self.modelLabel = $0 }
        ComposerParts.showValue(words.value, of: control)
        return control
    }

    private func nameModel(_ control: Button?) {
        let title = L10n.string("Select model")
        guard let control else { return }
        try? ToolTipService.setToolTip(control, namesModelKey ? WindowsShortcut.openModelMenu.named(title) : title)
    }

    func openModelMenu(atModels: Bool = false) {
        openModel?(atModels)
    }

    private func attach(key: String, to control: Button, canChoose: Bool, menu: @escaping () -> FlyoutBase?) {
        drawn[key] = control
        if focused?.key == key { focusWhenLoaded(control, key: key) }
        if opening?.key == key { openWhenLoaded(control, key: key, unprepared: menu) }
        guard canChoose else {
            control.click.addHandler { [weak self] sender, _ in
                guard let self, let control = sender as? Button else { return }
                self.startsAtModels = false
                self.wait(for: key, at: control)
            }
            return
        }
        guard let made = menu() else { return }
        made.placement = .top
        made.opened.addHandler { [weak self] _, _ in self?.drawn[key]?.background = WindowsTheme.selectedFill.brush }
        made.closed.addHandler { [weak self] _, _ in self?.drawn[key]?.background = ComposerParts.clear }
        if key == "model", designPicker == nil {
            made.opening.addHandler { [weak self] _, _ in
                Task { await self?.readModelChoices(hasChoices: true) }
            }
        }
        control.flyout = made
        hold(for: made)
    }

    private func openWhenLoaded(_ control: Button, key: String, unprepared: @escaping () -> FlyoutBase?) {
        control.loaded.addHandler { [weak self] sender, _ in
            guard let self, let opening = self.opening, opening.key == key, let control = sender as? Button else { return }
            self.opening = nil
            guard ContinuousClock.now < opening.until else { return }
            if let flyout = control.flyout {
                try? flyout.showAt(control)
            } else if key == "model" {
                self.sayUnavailable(at: control)
            } else if let flyout = unprepared() {
                flyout.placement = .top
                self.hold(for: flyout)
                try? flyout.showAt(control)
            }
        }
    }

    private func sayUnavailable(at control: Button) {
        let flyout = ComposerWaitFlyout()
        flyout.sayUnavailable { [weak self] in self?.prepareWaiting("model") }
        show(flyout, at: control)
    }

    private func show(_ flyout: ComposerWaitFlyout, at control: Button) {
        waitFlyout = flyout
        hold(for: flyout.view)
        flyout.view.opened.addHandler { [weak self] _, _ in self?.finishWaiting() }
        try? flyout.view.showAt(control)
    }

    private func focusWhenLoaded(_ control: Button, key: String) {
        control.loaded.addHandler { [weak self] sender, _ in
            guard let self, let focused = self.focused, focused.key == key, let control = sender as? Button else { return }
            self.focused = nil
            if WindowKeyboard.holds(focused.promise) { WindowKeyboard.give(to: control) }
        }
    }

    private func readModelChoices(hasChoices: Bool) async {
        if let prepareModels { await prepareModels(hasChoices) } else { await prepare() }
    }

    private func wait(for key: String, at control: Button) {
        show(ComposerWaitFlyout(), at: control)
        prepareWaiting(key)
    }

    private func prepareWaiting(_ key: String) {
        waitFlyout?.sayLoading()
        waitingKey = key
        redrawsAfterMenu = true
        guard !isPreparing else { return }
        isPreparing = true
        let visit = visit
        Task {
            if key == "model" { await readModelChoices(hasChoices: false) } else { await prepare() }
            await Task.yield()
            guard visit == self.visit else { return }
            isPreparing = false
            guard waitFlyout?.view.isOpen == true else {
                startsAtModels = false
                redraw()
                return
            }
            finishWaiting()
        }
    }

    private func finishWaiting() {
        guard !isPreparing, let key = waitingKey, let flyout = waitFlyout?.view, flyout.isOpen else { return }
        waitingKey = nil
        opening = Opening(key: key, until: .now + Opening.life)
        redrawsAfterMenu = true
        try? flyout.hide()
    }

    private func flyout(_ choices: ComposerChoicesFlyout, apply: ComposerApplyPath,
                        confirmations: [String: ComposerPermissionSlot.Confirmation] = [:]) -> Flyout {
        choices.make { [weak self] value in
            guard let self else { return }
            self.closeMenus()
            guard choices.canChoose, let selector = choices.selector, value != selector.currentValue else { return }
            self.pick(value, id: selector.id, apply: apply, confirmation: confirmations[value])
        }
    }

    private func modelPicker(_ slot: ComposerModelSlot, at control: @escaping @MainActor () -> Button?) -> Flyout {
        let picker = ComposerModelPicker(slot)
        picker.start = { [weak self] in
            let atModels = self?.startsAtModels == true
            self?.startsAtModels = false
            return .init(atModels: atModels, byKeyboard: control()?.focusState != .pointer)
        }
        picker.onPick = { [weak self] id, value, apply in self?.pick(value, id: id, apply: apply, confirmation: nil) }
        self.picker = picker
        return picker.flyout
    }

    private func designModelPicker(_ slot: ComposerModelSlot, harness: HarnessKind) -> Flyout {
        let picker = DesignModelPicker(slot, harness: harness, source: modelSource)
        picker.chip = { [weak self] in self?.drawn["model"] }
        picker.prepare = { [weak self] in await self?.readModelChoices(hasChoices: $0) }
        picker.redraw = { [weak self] in self?.redraw() }
        picker.onHarness = { [weak self] in self?.modelIcon?.source = HarnessIcon.element(for: $0)?.source }
        picker.onPick = { [weak self] id, value, apply in self?.pick(value, id: id, apply: apply, confirmation: nil) }
        designPicker = picker
        return picker.flyout
    }

    private func pick(_ value: String, id: String, apply: ComposerApplyPath,
                      confirmation: ComposerPermissionSlot.Confirmation?) {
        guard let confirmation else {
            choose(id, value, apply)
            return
        }
        if let confirm {
            confirm(confirmation) { [weak self] in self?.choose(id, value, apply) }
            return
        }
        guard let root = host()?.xamlRoot else {
            redraw()
            return
        }
        let dialog = ContentDialog()
        dialog.title = confirmation.title
        dialog.content = confirmation.message
        dialog.primaryButtonText = confirmation.confirm
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: root)
        question = dialog
        let visit = visit
        Task {
            let result = try? await dialog.showAsync()?.get()
            question = nil
            guard let result, result == .primary, visit == self.visit else {
                redraw()
                return
            }
            choose(id, value, apply)
        }
    }
}
