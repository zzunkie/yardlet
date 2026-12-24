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
    var redraw: () -> Void = {}
    var host: () -> FrameworkElement? = { nil }
    var confirm: ((ComposerPermissionSlot.Confirmation, @escaping @MainActor () -> Void) -> Void)?

    private var isPreparing = false
    private var opensAfterPreparing: String?
    private var openModel: (() -> Void)?
    private var menus: [FlyoutBase] = []
    private var redrawsAfterMenu = false

    private(set) var modelLabel: ComposerParts.ControlLabel?

    func holdsForMenu() -> Bool {
        guard menus.contains(where: \.isOpen) else {
            menus = []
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
        var controls: [UIElement] = [modeControl(options), permissionControl(options)].compactMap { $0 }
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
            return indicator
        case let .selector(selector, canChoose, apply)?:
            let title = ProviderCapabilityAccessibility.selectedChoiceName(for: selector)
            let control = ComposerParts.control(title: title, chevron: true, name: selector.name)
            try? ToolTipService.setToolTip(control, selector.name)
            attach(key: "mode", to: control, canChoose: canChoose) { [weak self] in
                self?.menu(selector, apply: apply, confirmations: [:])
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
        let canChoose = permission.canChoose && !permission.preparesBeforeOpening
        attach(key: "permission", to: control, canChoose: canChoose || permission.explanation != nil) { [weak self] in
            guard let self else { return nil }
            if let selector = permission.selector, permission.showsChoices, permission.canChoose {
                return self.menu(selector, apply: permission.apply, confirmations: permission.confirmations)
            }
            let menu = MenuFlyout()
            let current = MenuFlyoutItem()
            current.text = permission.title
            current.isEnabled = false
            menu.items.append(current)
            if let explanation = permission.explanation {
                let line = MenuFlyoutItem()
                line.text = explanation.text
                line.isEnabled = false
                menu.items.append(line)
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
        openModel = { [weak self] in
            guard control.isEnabled else { return }
            if let flyout = control.flyout {
                try? flyout.showAt(control)
            } else if !canChoose {
                self?.prepareThenOpen("model")
            }
        }
        return [control]
    }

    func openModelMenu() {
        openModel?()
    }

    private func attach(key: String, to control: Button, canChoose: Bool, menu: @escaping () -> MenuFlyout?) {
        guard canChoose else {
            control.click.addHandler { [weak self] _, _ in self?.prepareThenOpen(key) }
            return
        }
        guard let made = menu() else { return }
        made.placement = .top
        if key == "model" {
            made.opening.addHandler { [weak self] _, _ in
                Task { await self?.readModelChoices(hasChoices: true) }
            }
        }
        control.flyout = made
        hold(for: made)
        if opensAfterPreparing == key {
            control.loaded.addHandler { [weak self] sender, _ in
                guard let self, self.opensAfterPreparing == key, let control = sender as? Button else { return }
                self.opensAfterPreparing = nil
                try? control.flyout?.showAt(control)
            }
        }
    }

    private func readModelChoices(hasChoices: Bool) async {
        if let prepareModels { await prepareModels(hasChoices) } else { await prepare() }
    }

    private func prepareThenOpen(_ key: String) {
        guard !isPreparing else { return }
        isPreparing = true
        redraw()
        Task {
            if key == "model" { await readModelChoices(hasChoices: false) } else { await prepare() }
            isPreparing = false
            opensAfterPreparing = key
            redraw()
        }
    }

    private func menu(_ selector: ProviderCapabilitySelector, apply: ComposerApplyPath,
                      confirmations: [String: ComposerPermissionSlot.Confirmation]) -> MenuFlyout {
        let menu = MenuFlyout()
        append(selector, to: menu, apply: apply, confirmations: confirmations)
        return menu
    }

    @discardableResult
    private func append(_ selector: ProviderCapabilitySelector, to menu: MenuFlyout, apply: ComposerApplyPath,
                        confirmations: [String: ComposerPermissionSlot.Confirmation]) -> [RadioMenuFlyoutItem] {
        selector.choices.map { choice in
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
                self.pick(value, id: selector.id, apply: apply, confirmation: confirmations[value])
            }
            menu.items.append(item)
            return item
        }
    }

    private func modelMenu(_ menu: ComposerModelMenu, apply: ComposerApplyPath) -> MenuFlyout {
        let flyout = MenuFlyout()
        let models = menu.model.map { append($0, to: flyout, apply: apply, confirmations: [:]) }
        if let effort = menu.effort {
            if menu.model != nil { flyout.items.append(MenuFlyoutSeparator()) }
            let heading = MenuFlyoutItem()
            heading.text = effort.name
            heading.isEnabled = false
            flyout.items.append(heading)
            append(effort, to: flyout, apply: apply, confirmations: [:])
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
                append(speed, to: flyout, apply: apply, confirmations: [:])
            }
        }
        if let model = menu.model, let models { takeNumbers(model, models, in: flyout, apply: apply) }
        return flyout
    }

    private func takeNumbers(_ selector: ProviderCapabilitySelector, _ choices: [RadioMenuFlyoutItem], in menu: MenuFlyout,
                             apply: ComposerApplyPath) {
        for (index, item) in choices.prefix(NumberKeys.last).enumerated() where !item.isChecked {
            item.keyboardAcceleratorTextOverride = "\(index + 1)"
        }
        let shown = choices.first(where: \.isChecked) ?? choices.first
        menu.opened.addHandler { _, _ in _ = try? shown?.focus(.programmatic) }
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
        guard let host = host(), let root = host.xamlRoot else {
            redraw()
            return
        }
        let dialog = ContentDialog()
        dialog.title = confirmation.title
        dialog.content = confirmation.message
        dialog.primaryButtonText = confirmation.confirm
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.xamlRoot = root
        dialog.requestedTheme = host.actualTheme
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else {
                redraw()
                return
            }
            choose(id, value, apply)
        }
    }
}
