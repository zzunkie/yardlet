import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class TaskSuggestionOptionsFlyout {
    var onClosed: () -> Void = {}
    private let source: any TaskSuggestionOptionsSource
    private let flyout = Flyout()
    private let content = StackPanel()
    private let card: FrameworkElement
    private let place: Point
    private var generation = 0
    private var modelsRead: AnyHashable?
    private var accountsChecked: AnyHashable?
    private var isAsking = false
    private var isWithdrawn = false
    private var question: ContentDialog?
    private var rowMenus: [MenuFlyout] = []
    private var drawsAfterMenu = false
    private var startButton: Button?
    private var waitsForStart = false

    init(source: any TaskSuggestionOptionsSource, card: FrameworkElement, place: Point) {
        self.source = source
        self.card = card
        self.place = place
        content.spacing = 10
        content.width = 368
        flyout.placement = .bottomEdgeAlignedLeft
        InterfaceFonts.shared.fill(flyout, with: content)
        content.previewKeyDown.addHandler { [weak self] _, _ in self?.waitsForStart = false }
        flyout.opened.addHandler { [weak self] _, _ in
            self?.waitsForStart = true
            self?.focusStart()
        }
        flyout.closed.addHandler { [weak self] _, _ in
            guard let self, !self.isAsking, !self.flyout.isOpen else { return }
            self.generation += 1
            self.onClosed()
        }
    }

    func show() {
        follow()
        let options = FlyoutShowOptions()
        options.position = place
        options.placement = .bottomEdgeAlignedLeft
        try? flyout.showAt(card, options)
    }

    func withdraw() {
        guard !isWithdrawn else { return }
        isWithdrawn = true
        generation += 1
        for menu in rowMenus where menu.isOpen { try? menu.hide() }
        try? flyout.hide()
        try? question?.hide()
    }

    private func focusStart() {
        guard waitsForStart, flyout.isOpen, let startButton, startButton.isEnabled,
              !WindowKeyboard.waits(for: content, { [weak self] in self?.focusStart() }) else { return }
        waitsForStart = false
        try? content.updateLayout()
        _ = try? startButton.focus(.programmatic)
    }

    private func follow() {
        generation += 1
        let current = generation
        let menus = withObservationTracking { source.menus() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        if rowMenus.contains(where: \.isOpen) {
            drawsAfterMenu = true
        } else {
            draw(menus)
            focusStart()
        }
        prepare(menus)
    }

    private func rowMenuClosed() {
        guard drawsAfterMenu, flyout.isOpen, !rowMenus.contains(where: \.isOpen) else { return }
        follow()
    }

    private func prepare(_ menus: TaskSuggestionOptionsMenus) {
        if let models = menus.loadModels, models.id != modelsRead {
            modelsRead = models.id
            Task { await models.run() }
        }
        if let accounts = menus.checkAccounts, accounts.id != accountsChecked {
            accountsChecked = accounts.id
            Task { await accounts.run() }
        }
    }

    private func draw(_ menus: TaskSuggestionOptionsMenus) {
        let held = KeptKeyboard(in: content)
        defer { held?.restore(in: content) }
        content.children.clear()
        rowMenus = []
        drawsAfterMenu = false
        if let parent = menus.parentLabel {
            content.children.append(ConversationStyle.prose(parent, size: 12, tone: .secondary, selectable: false))
        }
        row(L10n.string("Harness"), value: menus.harness.displayName, logo: HarnessIcon.element(for: menus.harness, size: 14),
            menu: menus.harnesses.map { harness in
            Choice(harness.displayName) { [weak self] in self?.source.menus().chooseHarness(harness) }
        })
        if let account = menus.account {
            row(L10n.string("Account"), value: account.title, glyph: "\u{E77B}", menu: account.items.map { item in
                let id = item.id
                return Choice(item.title, isChosen: item.isChosen, isEnabled: item.isEnabled) { [weak self] in
                    self?.source.menus().chooseAccount(id)
                }
            })
        }
        placeRow(menus)
        runRow(menus)
        if let model = menus.options.model {
            for selector in [model.menu.model, model.menu.effort, model.menu.speed].compactMap({ $0 }) {
                row(selector.name, value: ProviderCapabilityAccessibility.selectedChoiceName(for: selector),
                    isEnabled: model.menu.canChoose, menu: selector.choices.map { option in
                        let value = option.value, id = selector.id
                        return Choice(option.name, isChosen: value == selector.currentValue) { [weak self] in
                            self?.pick { $0.options.model?.apply.choice(id: id, value: value) }
                        }
                    })
            }
        }
        if let permission = menus.options.permission { permissionRow(permission) }
        let isDesign = NewDesign.shows(.conversation), title = L10n.string("Start")
        let begin: @MainActor () -> Void = { [weak self] in self?.start() }
        let start = isDesign ? DesignParts.button(title, as: .primary, size: .small, action: begin)
            : ConversationStyle.prominentButton(title, action: begin)
        start.horizontalAlignment = .right
        start.isEnabled = menus.canStart
        if !isDesign {
            start.fontSize = 12
            start.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        }
        KeptKeyboard.name(start, "start")
        startButton = start
        content.children.append(start)
    }

    private struct Choice {
        let title: String
        let isChosen: Bool
        let isEnabled: Bool
        let choose: @MainActor () -> Void

        init(_ title: String, isChosen: Bool = false, isEnabled: Bool = true, choose: @escaping @MainActor () -> Void) {
            self.title = title
            self.isChosen = isChosen
            self.isEnabled = isEnabled
            self.choose = choose
        }
    }

    private func pick(_ choice: (TaskSuggestionOptionsMenus) -> ComposerSessionChoice?) {
        let menus = source.menus()
        if let picked = choice(menus) { menus.pick(picked) }
    }

    private func row(_ name: String, value: String, glyph: String? = nil, logo: FrameworkElement? = nil,
                     tint: ThemeColor = WindowsTheme.secondaryText, isEnabled: Bool = true, menu choices: [Choice]) {
        let menu = choices.isEmpty ? nil : MenuFlyout()
        if let menu { append(choices, to: menu) }
        row(name, value: value, glyph: glyph, logo: logo, tint: tint, isEnabled: isEnabled, flyout: menu)
    }

    private func append(_ choices: [Choice], to menu: MenuFlyout) {
        for choice in choices {
            let item = ToggleMenuFlyoutItem()
            item.text = choice.title
            item.isChecked = choice.isChosen
            item.isEnabled = choice.isEnabled
            let choose = choice.choose
            item.click.addHandler { _, _ in choose() }
            menu.items.append(item)
        }
    }

    private func row(_ name: String, value: String, glyph: String? = nil, logo: FrameworkElement? = nil,
                     tint: ThemeColor = WindowsTheme.secondaryText, isEnabled: Bool = true, flyout menu: MenuFlyout?) {
        let line = Grid()
        line.columnSpacing = 12
        line.minHeight = 28
        let names = min(100 * TextScale.shared.value.ratio(ConversationStyle.calloutSize), 160).rounded(.up)
        SidebarStyle.columns(line, [SidebarStyle.pixels(names), SidebarStyle.star])
        let label = ConversationStyle.prose(name, size: ConversationStyle.calloutSize, tone: .secondary, selectable: false)
        label.verticalAlignment = .center
        line.children.append(label)
        let control = ComposerParts.control(title: value, glyph: glyph, chevron: menu != nil, tint: tint,
                                            name: L10n.format("%@: %@", name, value)) { $0.title.maxWidth = 310 - names }
        if let logo { (control.content as? StackPanel)?.children.insertAt(0, logo) }
        KeptKeyboard.name(control, "row \(name)")
        control.horizontalAlignment = .left
        control.isEnabled = isEnabled && menu != nil
        if let menu {
            menu.placement = .bottomEdgeAlignedLeft
            control.flyout = menu
            rowMenus.append(menu)
            menu.opening.addHandler { [weak self] _, _ in self?.waitsForStart = false }
            menu.closed.addHandler { [weak self] _, _ in
                Task { @MainActor in self?.rowMenuClosed() }
            }
        }
        try? Grid.setColumn(control, 1)
        line.children.append(control)
        content.children.append(line)
    }

    private func placeRow(_ menus: TaskSuggestionOptionsMenus) {
        let place = menus.place
        let menu = MenuFlyout()
        if menus.chooseFolder != nil {
            menu.items.append(ComposerParts.menuItem(L10n.string("Choose folder…")) { [weak self] in self?.chooseFolder() })
        }
        append([Choice(L10n.string("Chat (no project)"), isChosen: place.startsAsChat) { [weak self] in
            self?.source.menus().choosePlace(nil)
        }], to: menu)
        if !place.projects.isEmpty {
            menu.items.append(MenuFlyoutSeparator())
            append(place.projects.map { project in
                let id = project.id
                return Choice(project.title, isChosen: project.isChosen) { [weak self] in self?.source.menus().choosePlace(id) }
            }, to: menu)
        }
        row(L10n.string("taskSuggestion.where"), value: place.title,
            glyph: place.startsAsChat ? "\u{E8BD}" : ComposerParts.Glyph.folder, flyout: menu)
    }

    private func runRow(_ menus: TaskSuggestionOptionsMenus) {
        let name = L10n.string("Where to run")
        switch menus.run {
        case let .choosable(inWorktree)?:
            row(name, value: L10n.string(inWorktree ? "New worktree" : "Local"),
                glyph: inWorktree ? ConversationStyle.Glyph.branch : RailCards.Glyph.computer, menu: [
                Choice(L10n.string("Work locally"), isChosen: !inWorktree) { [weak self] in
                    self?.source.menus().chooseWorktree(false)
                },
                Choice(L10n.string("New worktree"), isChosen: inWorktree) { [weak self] in
                    self?.source.menus().chooseWorktree(true)
                }
            ])
        case .localOnly?:
            row(name, value: L10n.string("Local"), glyph: RailCards.Glyph.computer, flyout: nil)
            content.children.append(ConversationStyle.prose(
                L10n.string("The folder isn't in a Git repository, so it can't have a worktree."), size: 12,
                tone: .tertiary, selectable: false))
        case nil:
            break
        }
    }

    private func choosePermission(_ value: String) {
        guard let slot = source.menus().options.permission, let id = slot.selector?.id else { return }
        guard let confirmation = slot.confirmations[value] else { return pickPermission(value, id: id) }
        confirm(confirmation) { [weak self] in
            self?.pickPermission(value, id: id)
            self?.reopen()
        } cancelled: { [weak self] in self?.reopen() }
    }

    private func pickPermission(_ value: String, id: String) {
        pick { $0.options.permission?.apply.choice(id: id, value: value) }
    }

    private func permissionRow(_ slot: ComposerPermissionSlot) {
        let choices = (slot.selector?.choices ?? []).map { option in
            let value = option.value, isChosen = value == slot.selector?.currentValue
            return Choice(option.name, isChosen: isChosen) { [weak self] in
                guard !isChosen else { return }
                self?.choosePermission(value)
            }
        }
        row(L10n.string("Permissions"), value: slot.title, glyph: ComposerParts.Glyph.shield,
            tint: slot.isElevated ? ComposerParts.orange : WindowsTheme.secondaryText,
            isEnabled: slot.canChoose && slot.showsChoices, menu: choices)
    }

    private func start() {
        let menus = source.menus()
        guard let confirmation = menus.startConfirmation else {
            menus.start(false)
            try? flyout.hide()
            return
        }
        confirm(confirmation) { [weak self] in
            self?.source.menus().start(true)
            self?.finish()
        } cancelled: { [weak self] in self?.reopen() }
    }

    private func chooseFolder() {
        isAsking = true
        try? flyout.hide()
        guard let choose = source.menus().chooseFolder else { return reopen() }
        choose { [weak self] in self?.reopen() }
    }

    private func reopen() {
        isAsking = false
        guard !isWithdrawn, card.isLoaded, card.xamlRoot != nil else { return finish() }
        show()
    }

    private func finish() {
        isAsking = false
        generation += 1
        onClosed()
    }

    private func confirm(_ confirmation: ComposerPermissionSlot.Confirmation,
                         confirmed: @escaping @MainActor () -> Void, cancelled: @escaping @MainActor () -> Void) {
        guard let root = card.xamlRoot else { return }
        isAsking = true
        try? flyout.hide()
        let dialog = ContentDialog()
        dialog.title = confirmation.title
        dialog.content = confirmation.message
        dialog.primaryButtonText = confirmation.confirm
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: root)
        question = dialog
        Task {
            let result = try? await dialog.showAsync()?.get()
            question = nil
            if result == .primary, !isWithdrawn { confirmed() } else { cancelled() }
        }
    }
}
