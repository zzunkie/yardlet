import Foundation
import UWP
import WinUI

struct BrowserPanelVaultBars: Equatable {
    var save: BrowserVaultSaveOffer?
    var setup: BrowserVaultSetupOffer?
    var code: BrowserVaultCodeOffer?
    var password: BrowserVaultPasswordOffer?
    var signIn: BrowserVaultSignInOffer?
    var link: BrowserVaultLinkOffer?

    init() {}

    @MainActor
    init(_ panel: some BrowserVaultPanel) {
        save = panel.vaultOffer
        setup = panel.vaultSetupOffer
        code = panel.vaultCodeOffer
        password = panel.vaultPasswordOffer
        signIn = panel.vaultSignInOffer
        link = panel.vaultLinkOffer
    }

    var kinds: [String] {
        [save.map { _ in "save" }, setup.map { _ in "setup" }, code.map { _ in "code" }, password.map { _ in "new password" },
         signIn.map { _ in "sign-in" }, link.map { _ in "link" }].compactMap { $0 }
    }
}

@MainActor
extension BrowserPanelVaultBars {
    private static let person = "\u{E77B}"
    private static let pictureCode = "\u{ED14}"

    func draw(for panel: BrowserPanelVault, after old: BrowserPanelVaultBars) {
        let stack = panel.bars, held = KeptKeyboard(in: panel.bars)
        stack.children.clear()
        let bars: [(bar: Border?, isSame: Bool)] = [
            (save.map { Self.save($0, panel) }, save == old.save),
            (setup.map { Self.setup($0, panel) }, setup == old.setup),
            (code.map { Self.code($0, panel) }, code == old.code),
            (password.map { Self.password($0, panel) }, password == old.password),
            (signIn.map { Self.signIn($0, panel) }, signIn == old.signIn),
            (link.map { Self.link($0, panel) }, link == old.link)
        ]
        for (place, shown) in bars.enumerated() {
            guard let bar = shown.bar else { continue }
            for (index, control) in KeptKeyboard.controls(in: bar).enumerated() {
                KeptKeyboard.name(control, "password bar \(place) \(index)")
            }
            stack.children.append(bar)
        }
        panel.log.write("browser password bars: \(kinds)")
        guard let held else { return }
        let give: @MainActor () -> Void = { [weak panel] in
            if !bars.contains(where: { $0.isSame && held.returns(to: $0.bar) }) { panel?.focusPage() }
        }
        if WindowKeyboard.mayMove(in: stack, later: give) { give() }
    }

    private static func save(_ offer: BrowserVaultSaveOffer, _ panel: BrowserPanelVault) -> Border {
        let accept: @MainActor (BrowserVaultTarget?) -> Void = { [weak panel] choice in
            Task { await panel?.acceptVaultOffer(offer, into: choice) }
        }
        var actions: [UIElement] = [
            ConversationStyle.grayButton(L10n.string("Not for This Site")) { [weak panel] in panel?.neverSaveHere() }
        ]
        if offer.offersChoice {
            var choices = offer.choices.map { item in
                Choice(title: BrowserVaultSaveOffer.title(of: item)) { accept(.item(item)) }
            }
            choices.append(Choice(title: L10n.string("New Item"), isApart: true) { accept(.newItem) })
            actions.append(split(offer.actionTitle, choices) { accept(nil) })
        } else {
            actions.append(ConversationStyle.grayButton(offer.actionTitle) { accept(nil) })
        }
        actions.append(BrowserPanelParts.closeButton { [weak panel] in panel?.vaultOffer = nil })
        return BrowserPanelParts.bar(PasswordParts.key, offer.question, isNarrow: panel.isNarrow, actions: actions)
    }

    private static func setup(_ offer: BrowserVaultSetupOffer, _ panel: BrowserPanelVault) -> Border {
        let accept: @MainActor (BrowserVaultTarget?) -> Void = { [weak panel] choice in
            Task { await panel?.acceptSetupOffer(offer, into: choice) }
        }
        var actions: [UIElement] = [notNow { [weak panel] in panel?.dismissSetupOffer() }]
        if offer.isImport {
            actions.append(ConversationStyle.grayButton(L10n.string("Import")) { accept(nil) })
        } else if offer.choices.isEmpty {
            actions.append(ConversationStyle.grayButton(L10n.string("Save")) { accept(nil) })
        } else {
            var choices = offer.choices.map { item in
                Choice(title: BrowserVaultSetupOffer.title(of: item)) { accept(.item(item)) }
            }
            choices.append(Choice(title: L10n.string("New Item"), isApart: true) { accept(.newItem) })
            actions.append(split(L10n.string("Save"), choices) { accept(nil) })
        }
        return BrowserPanelParts.bar(pictureCode, offer.question, isNarrow: panel.isNarrow, actions: actions)
    }

    private static func code(_ offer: BrowserVaultCodeOffer, _ panel: BrowserPanelVault) -> Border {
        let another = Choice(title: L10n.string("Choose Another Code…"), isApart: true) { [weak panel] in
            panel?.openVaultPicker(codes: true)
        }
        let fill = L10n.string("Fill Code")
        let button: UIElement
        if offer.items.count == 1 {
            let item = offer.items[0]
            button = split(fill, [another]) { [weak panel] in panel?.fillCodeForPerson(item) }
        } else {
            button = drop(fill, offer.items.map { item in
                Choice(title: item.menuTitle) { [weak panel] in panel?.fillCodeForPerson(item) }
            } + [another])
        }
        return BrowserPanelParts.bar(PasswordParts.code, offer.question, isNarrow: panel.isNarrow, actions: [
            notNow { [weak panel] in panel?.vaultCodeOffer = nil }, button
        ])
    }

    private static func password(_ offer: BrowserVaultPasswordOffer, _ panel: BrowserPanelVault) -> Border {
        BrowserPanelParts.bar(PasswordParts.key, offer.question, isNarrow: panel.isNarrow, actions: [
            notNow { [weak panel] in panel?.vaultPasswordOffer = nil },
            ConversationStyle.grayButton(L10n.string("Use Strong Password")) { [weak panel] in panel?.useStrongPassword() }
        ])
    }

    private static func signIn(_ offer: BrowserVaultSignInOffer, _ panel: BrowserPanelVault) -> Border {
        let fill = L10n.string("Fill")
        let button: UIElement
        if offer.items.count == 1 {
            let item = offer.items[0]
            button = ConversationStyle.grayButton(fill) { [weak panel] in panel?.fillFromSignInOffer(item) }
        } else {
            button = drop(fill, offer.items.map { item in
                Choice(title: item.menuTitle) { [weak panel] in panel?.fillFromSignInOffer(item) }
            })
        }
        return BrowserPanelParts.bar(person, offer.question, isNarrow: panel.isNarrow, actions: [
            notNow { [weak panel] in panel?.dismissSignInOffer() }, button
        ])
    }

    private static func link(_ offer: BrowserVaultLinkOffer, _ panel: BrowserPanelVault) -> Border {
        BrowserPanelParts.bar(PasswordParts.key, offer.question, isNarrow: panel.isNarrow, actions: [
            notNow { [weak panel] in panel?.vaultLinkOffer = nil },
            ConversationStyle.grayButton(L10n.string("Save")) { [weak panel] in
                Task { await panel?.acceptVaultLinkOffer(offer) }
            }
        ])
    }

    private struct Choice {
        var title: String
        var isApart = false
        var choose: @MainActor () -> Void

        init(title: String, isApart: Bool = false, choose: @escaping @MainActor () -> Void) {
            self.title = title
            self.isApart = isApart
            self.choose = choose
        }
    }

    private static func notNow(_ action: @escaping @MainActor () -> Void) -> Button {
        ConversationStyle.grayButton(L10n.string("Not Now"), action: action)
    }

    private static func menu(_ choices: [Choice]) -> MenuFlyout {
        let menu = MenuFlyout()
        for choice in choices {
            if choice.isApart, menu.items.size > 0 { menu.items.append(MenuFlyoutSeparator()) }
            menu.items.append(ComposerParts.menuItem(choice.title, action: choice.choose))
        }
        return menu
    }

    private static func split(_ title: String, _ choices: [Choice], action: @escaping @MainActor () -> Void) -> SplitButton {
        let button = SplitButton()
        button.content = title
        PasswordParts.makeCompact(button)
        button.click.addHandler { _, _ in action() }
        button.flyout = menu(choices)
        try? AutomationProperties.setName(button, title)
        return button
    }

    private static func drop(_ title: String, _ choices: [Choice]) -> Button {
        let button = ConversationStyle.grayButton(title) {}
        button.content = ConversationStyle.row([
            ConversationStyle.text(title, size: ConversationStyle.captionSize, selectable: false, wraps: false),
            ComposerParts.glyph(ComposerParts.Glyph.chevronDown, size: 8)
        ])
        button.flyout = menu(choices)
        return button
    }
}
