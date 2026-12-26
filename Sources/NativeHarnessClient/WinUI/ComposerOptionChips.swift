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
    private var startsAtEffort = false
    private var openModel: ((_ atEffort: Bool) -> Void)?
    private var menus: [FlyoutBase] = []
    private var redrawsAfterMenu = false
    private var drawn: [String: Button] = [:]
    private var focused: String?
    private var visit = 0
    private var question: ContentDialog?

    private(set) var modelLabel: ComposerParts.ControlLabel?

    @discardableResult
    func leaveTask() -> Bool {
        let wasPreparing = isPreparing
        visit += 1
        isPreparing = false
        waitingKey = nil
        opening = nil
        startsAtEffort = false
        closeMenus()
        try? question?.hide()
        return wasPreparing
    }

    func holdsForMenu() -> Bool {
        guard menus.contains(where: \.isOpen) else {
            menus = []
            focused = drawn.first { $0.value.focusState != .unfocused }?.key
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
            try? ToolTipService.setToolTip(indicator, L10n.string("Turn plan mode off"))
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
        try? ToolTipService.setToolTip(control, permission.help ?? permission.accessibilityHint)
        attach(key: "permission", to: control, canChoose: !permission.preparesBeforeOpening) { [weak self] in
            self?.flyout(ComposerChoicesFlyout(permission), apply: permission.apply, confirmations: permission.confirmations)
        }
        return control
    }

    private func skillsControl(_ options: ComposerSessionOptions) -> Button? {
        guard let skills = options.skills?.skills, let insertSkill else { return nil }
        let control = ComposerParts.control(title: L10n.string("Skills"), glyph: ComposerParts.Glyph.skill, chevron: true)
        try? ToolTipService.setToolTip(control, L10n.string("Insert skill"))
        attach(key: "skills", to: control, canChoose: true) { [manageSkills] in
            let menu = MenuFlyout()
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
        modelLabel = nil
        guard let slot = options.model else { return [] }
        let menu = slot.menu
        let control = ComposerParts.control(title: menu.triggerTitle, detail: menu.triggerDetail, chevron: true,
                                            name: L10n.string("Model")) { self.modelLabel = $0 }
        try? ToolTipService.setToolTip(control, L10n.string("Select model"))
        let canChoose = menu.canChoose && !menu.isEmpty
        attach(key: "model", to: control, canChoose: canChoose) { [weak self] in
            self?.modelMenu(menu, apply: slot.apply)
        }
        openModel = { [weak self] atEffort in
            guard let self, control.isEnabled else { return }
            self.startsAtEffort = atEffort
            if let flyout = control.flyout {
                try? flyout.showAt(control)
            } else {
                self.wait(for: "model", at: control)
            }
        }
        return [control]
    }

    func openModelMenu(atEffort: Bool = false) {
        openModel?(atEffort)
    }

    private func attach(key: String, to control: Button, canChoose: Bool, menu: @escaping () -> FlyoutBase?) {
        drawn[key] = control
        if focused == key { focusWhenLoaded(control, key: key) }
        if opening?.key == key { openWhenLoaded(control, key: key, unprepared: menu) }
        guard canChoose else {
            control.click.addHandler { [weak self] sender, _ in
                guard let self, let control = sender as? Button else { return }
                self.startsAtEffort = false
                self.wait(for: key, at: control)
            }
            return
        }
        guard let made = menu() else { return }
        made.placement = .top
        made.opened.addHandler { [weak self] _, _ in self?.drawn[key]?.background = WindowsTheme.selectedFill.brush }
        made.closed.addHandler { [weak self] _, _ in self?.drawn[key]?.background = ComposerParts.clear }
        if key == "model" {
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
            guard let self, self.focused == key, let control = sender as? Button else { return }
            self.focused = nil
            _ = try? control.focus(.programmatic)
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
                startsAtEffort = false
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

    @discardableResult
    private func append(_ selector: ProviderCapabilitySelector, _ choices: [ProviderCapabilityChoice]? = nil,
                        to menu: MenuFlyout, apply: ComposerApplyPath) -> [RadioMenuFlyoutItem] {
        (choices ?? selector.choices).map { choice in
            let item = RadioMenuFlyoutItem()
            item.text = choice.name
            item.groupName = selector.id
            item.isChecked = choice.value == selector.currentValue
            if let description = choice.description, !description.isEmpty {
                try? ToolTipService.setToolTip(item, description)
            }
            let value = choice.value
            item.click.addHandler { [weak self] _, _ in
                guard let self, value != selector.currentValue else { return }
                self.pick(value, id: selector.id, apply: apply, confirmation: nil)
            }
            menu.items.append(item)
            return item
        }
    }

    private func modelMenu(_ menu: ComposerModelMenu, apply: ComposerApplyPath) -> MenuFlyout {
        let flyout = MenuFlyout()
        let models = menu.model.map { append($0, to: flyout, apply: apply) } ?? []
        var levels: [RadioMenuFlyoutItem] = []
        if let effort = menu.effort {
            if menu.model != nil { flyout.items.append(MenuFlyoutSeparator()) }
            let heading = MenuFlyoutItem()
            heading.text = effort.name
            heading.isEnabled = false
            flyout.items.append(heading)
            let choices = ConversationSessionStatusProjection.orderedReasoningChoices(effort.choices)
            levels = append(effort, choices, to: flyout, apply: apply)
        }
        if let speed = menu.speed {
            if menu.model != nil || menu.effort != nil { flyout.items.append(MenuFlyoutSeparator()) }
            if speed.isBinarySpeedSwitch {
                let toggle = ToggleMenuFlyoutItem()
                toggle.text = speed.name
                toggle.isChecked = speed.currentValue == "on"
                if let description = speed.description { try? ToolTipService.setToolTip(toggle, description) }
                toggle.click.addHandler { [weak self] _, _ in
                    self?.pick(speed.currentValue == "on" ? "off" : "on", id: speed.id, apply: apply, confirmation: nil)
                }
                flyout.items.append(toggle)
            } else {
                let heading = MenuFlyoutItem()
                heading.text = speed.name
                heading.isEnabled = false
                flyout.items.append(heading)
                append(speed, to: flyout, apply: apply)
            }
        }
        if let model = menu.model { takeNumbers(model, models, in: flyout, apply: apply) }
        let model = models.first(where: \.isChecked) ?? models.first
        let level = levels.first(where: \.isChecked) ?? levels.first
        flyout.opened.addHandler { [weak self] _, _ in
            let startsAtEffort = self?.startsAtEffort == true
            self?.startsAtEffort = false
            _ = try? (startsAtEffort ? level ?? model : model ?? level)?.focus(.programmatic)
        }
        return flyout
    }

    private func takeNumbers(_ selector: ProviderCapabilitySelector, _ choices: [RadioMenuFlyoutItem], in menu: MenuFlyout,
                             apply: ComposerApplyPath) {
        for (index, item) in choices.prefix(NumberKeys.last).enumerated() where !item.isChecked {
            item.keyboardAcceleratorTextOverride = "\(index + 1)"
        }
        let values = selector.choices.prefix(NumberKeys.last).map(\.value)
        for item in menu.items {
            item?.keyDown.addHandler { [weak self] _, args in
                guard let self, let args, let number = NumberKeys.number(args),
                      values.indices.contains(number - 1) else { return }
                args.handled = true
                self.closeMenus()
                guard values[number - 1] != selector.currentValue else { return }
                self.pick(values[number - 1], id: selector.id, apply: apply, confirmation: nil)
            }
        }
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
