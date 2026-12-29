import Foundation
import UWP
import WinUI

@MainActor
final class BrowserSignInCard {
    let view = Grid()
    var answer: (_ name: String, _ password: String) -> Void = { _, _ in }
    var cancel: () -> Void = {}
    var keep: (_ words: WebPageSignInWords, _ question: Int) -> Void = { _, _ in }
    private(set) var hasKeyboard = false
    private var name: TextBox?
    private var password: PasswordBox?
    private var accept: Button?
    private var shadow: CardShadow?
    private var question: Int?
    private var shown = WebPageSignInWords()
    private var place = NewPlace()

    init() {
        view.background = SolidColorBrush(UWP.Color(a: 20, r: 0, g: 0, b: 0))
        view.visibility = .collapsed
        view.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        view.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
        view.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args else { return }
            switch args.key {
            case .escape: self.refuse()
            case .enter where self.isTyping: self.finish()
            default: return
            }
            args.handled = true
        }
    }

    func show(_ question: WebPageSignIn?, words: WebPageSignInWords, takesKeyboard: Bool) {
        typed()
        view.children.clear()
        shadow = nil
        name = nil
        password = nil
        accept = nil
        hasKeyboard = false
        view.visibility = question == nil ? .collapsed : .visible
        let isNew = question?.id != self.question
        self.question = question?.id
        shown = words
        if shown.name.isEmpty, shown.password.isEmpty, let refused = question?.refusedName { shown.name = refused }
        guard let question else { return }
        if isNew { place.appear() }
        let card = StackPanel()
        card.spacing = 10
        card.children.append(ConversationStyle.prose(L10n.string("Sign in"), size: 14, semibold: true))
        card.children.append(ConversationStyle.prose(L10n.format("%@ asks you to sign in", WebPageRules.signInSite(question.address)),
                                                     size: ConversationStyle.calloutSize))
        if question.refusedName != nil {
            card.children.append(ConnectorSetupParts.problem(L10n.string("The user name or password was not accepted.")))
        }
        let name = TextBox(), password = PasswordBox()
        name.text = shown.name
        password.password = shown.password
        name.placeholderText = L10n.string("User name")
        password.placeholderText = L10n.string("Password")
        try? AutomationProperties.setName(name, name.placeholderText)
        try? AutomationProperties.setName(password, password.placeholderText)
        name.isSpellCheckEnabled = false
        name.textChanged.addHandler { [weak self] _, _ in self?.typed() }
        password.passwordChanged.addHandler { [weak self] _, _ in self?.typed() }
        card.children.append(name)
        card.children.append(password)
        let accept = ConversationStyle.prominentButton(L10n.string("Sign in")) { [weak self] in self?.finish() }
        let buttons = ConversationStyle.row([
            ConversationStyle.grayButton(L10n.string("Cancel")) { [weak self] in self?.refuse() }, accept
        ], spacing: 8)
        buttons.horizontalAlignment = .right
        card.children.append(buttons)
        self.name = name
        self.password = password
        self.accept = accept
        drawAccept()
        let (raised, shadow) = BrowserDialogCard.raise(card)
        self.shadow = shadow
        view.children.append(raised)
        guard takesKeyboard else { return }
        try? view.updateLayout()
        focus()
    }

    func focus() {
        guard let name, let password else { return }
        _ = try? (name.text.isEmpty ? name as WinUI.Control : password).focus(.programmatic)
    }

    private var isTyping: Bool {
        (name?.focusState ?? .unfocused) != .unfocused || (password?.focusState ?? .unfocused) != .unfocused
    }

    private var canFinish: Bool { name?.text.isEmpty == false || password?.password.isEmpty == false }

    private func typed() {
        guard let question, let name, let password else { return }
        let words = WebPageSignInWords(name: name.text, password: password.password)
        drawAccept()
        guard words != shown else { return }
        shown = words
        place.wasUsed()
        keep(words, question)
    }

    private func refuse() {
        guard place.takesPress else { return }
        cancel()
    }

    private func drawAccept() {
        guard let accept else { return }
        ConnectorSetupParts.enable(accept, canFinish)
    }

    private func finish() {
        guard place.takesPress, canFinish, let name, let password else { return }
        answer(name.text, password.password)
    }
}
