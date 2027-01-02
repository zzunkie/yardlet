import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class UsageResetButton {
    enum Placement { case accountLimits, limitCard }

    enum Source {
        case account(AccountChoice, UsageResetContext)
        case host(load: @MainActor () async -> RemoteUsageReset?, use: @MainActor (String) async -> RemoteUsageReset?)
    }

    let view = Border()
    let flyout = Flyout()
    private let source: Source
    private let placement: Placement
    private let words: TextBlock
    private let card = StackPanel()
    private var generation = 0
    private var isOpen = false
    private var hostReset: RemoteUsageReset?
    private var hostReads = 0
    private var isPending = false
    private var hasFailed = false

    init(_ source: Source, placement: Placement) {
        self.source = source
        self.placement = placement
        words = ConversationStyle.text("", size: placement == .limitCard ? ConversationStyle.calloutSize : AccountListStyle.noteSize,
                                       selectable: false, wraps: false)
        words.foreground = (placement == .limitCard ? WindowsTheme.text : WindowsTheme.accentText).brush
        if placement == .accountLimits { words.fontWeight = UWP.FontWeight(weight: 500) }
        let mark = ComposerParts.glyph(ComposerParts.Glyph.retry, size: 10.5, color: WindowsTheme.accent)
        let content: UIElement = placement == .limitCard ? words : ConversationStyle.row([mark, words], spacing: 4)
        let button: Button
        if placement == .limitCard, NewDesign.shows(.conversation) {
            button = Button()
            button.content = content
            DesignParts.dress(button, as: .plain)
            DesignParts.shape(button, .small)
            words.fontSize = DesignParts.wordSize
            words.fontWeight = UWP.FontWeight(weight: 600)
        } else {
            button = ConversationStyle.plainButton(content, name: "") {}
        }
        HoverHint.show(L10n.string("Use a reset to restore this account's usage limits now"), on: button)
        KeyboardRest.prepare(card)
        card.width = 360
        card.spacing = 12
        InterfaceFonts.shared.fill(flyout, with: card)
        button.flyout = flyout
        view.child = button
        view.horizontalAlignment = placement == .limitCard ? .left : .right
        view.verticalAlignment = .center
        view.visibility = .collapsed
        flyout.opened.addHandler { [weak self] _, _ in self?.opened() }
        flyout.closed.addHandler { [weak self] _, _ in self?.closed() }
        follow()
        loadFromHost()
        if placement == .limitCard { check() }
    }

    private func check() {
        guard case let .account(choice, context) = source else { return }
        Task { await context.store.check(choice, runtimeSelections: context.runtimeSelections) }
    }

    private func opened() {
        isOpen = true
        check()
    }

    private func closed() {
        isOpen = false
        switch source {
        case let .account(choice, context): context.store.dismissUsageReset(for: choice)
        case .host: if !isPending { loadFromHost() }
        }
        follow()
    }

    func lookAgain() {
        if hostReset == nil, !isOpen { loadFromHost() }
    }

    private func loadFromHost() {
        guard case let .host(load, _) = source else { return }
        hostReads += 1
        let current = hostReads
        Task {
            let answer = await load()
            guard current == hostReads else { return }
            hostReset = answer
            hasFailed = false
            follow()
        }
    }

    private func read() -> (count: Int?, shown: UsageResetConfirmationState?) {
        switch source {
        case let .account(choice, context):
            (context.offeredCount(of: choice), context.confirmation(of: choice))
        case .host:
            (hostReset?.offeredCount, hostReset?.confirmation(isPending: isPending, hasFailed: hasFailed))
        }
    }

    private func follow() {
        generation += 1
        let current = generation
        let (count, shown) = withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        view.visibility = count != nil || isOpen ? .visible : .collapsed
        if let count {
            words.text = placement == .limitCard ? L10n.format("Use a reset (%lld left)", Int64(count))
                : UsageResetText.available(count)
            if let button = view.child as? Button { try? AutomationProperties.setName(button, words.text) }
        }
        if let shown { draw(shown) }
    }

    private func draw(_ shown: UsageResetConfirmationState) {
        let held = KeptKeyboard(in: card), rests = KeyboardRest.has(card)
        card.children.clear()
        let heading = StackPanel()
        heading.spacing = 3
        let title = SettingsGroup.text(shown.heading, isTitle: true)
        title.fontWeight = UWP.FontWeight(weight: 600)
        heading.children.append(title)
        heading.children.append(MiddleLabel(shown.title, size: SettingsStyle.detailFontSize, weight: 400).view)
        card.children.append(heading)
        if !shown.limits.isEmpty {
            let limits = StackPanel()
            limits.spacing = 6
            limits.children.append(Self.words(shown.limitsTitle))
            limits.children.append(AccountLimits.bars(shown.limits))
            card.children.append(limits)
        }
        if let left = shown.left {
            let lines = StackPanel()
            lines.spacing = 3
            if let next = shown.next { lines.children.append(Self.words(next)) }
            lines.children.append(Self.words(left, WindowsTheme.secondaryText))
            card.children.append(lines)
        }
        if let answer = shown.answer {
            let words = Self.words(answer, shown.isTrouble ? ComposerParts.orange : WindowsTheme.text)
            words.isTextSelectionEnabled = true
            WindowsTheme.dressSelection(of: words)
            WholeWords.offerCopy(on: words)
            card.children.append(words)
            if shown.hasFailed {
                card.children.append(SettingsGroup.text(
                    L10n.string("Trying again sends the same request, so no more than one reset is used.")))
            }
        }
        let last = Grid()
        last.columnSpacing = 12
        SidebarStyle.columns(last, [SidebarStyle.star, SidebarStyle.auto])
        if let url = shown.resets?.purchaseURL {
            let buy = ConversationStyle.plainButton(Self.words(L10n.string("Buy an instant reset…"), WindowsTheme.accentText),
                                                    name: L10n.string("Buy an instant reset…")) {
                WindowsBrowser.openLink(url)
            }
            buy.verticalAlignment = .center
            HoverHint.show(L10n.string("Not a banked reset: buying one resets your limits at once. You pay on ChatGPT."), on: buy)
            last.children.append(buy)
        }
        let actions = ConversationStyle.row(actions(shown), spacing: 8)
        try? Grid.setColumn(actions, 1)
        last.children.append(actions)
        card.children.append(last)
        guard held != nil || rests else { return }
        if shown.isAnswered, let done = KeptKeyboard.controls(in: actions).first {
            done.leaveOutQuickPress()
            WindowKeyboard.give(to: done)
        } else if held?.returns(to: last) != true {
            KeyboardRest.take(in: card)
        }
    }

    private func actions(_ shown: UsageResetConfirmationState) -> [UIElement] {
        let close: @MainActor () -> Void = { [weak self] in try? self?.flyout.hide() }
        switch shown.state {
        case .using:
            return [ConversationStyle.spinner(size: 14),
                    Self.words(L10n.string("Resetting your limits…"), WindowsTheme.secondaryText)]
        case .answered: return [ConversationStyle.prominentButton(L10n.string("Done"), action: close)]
        case .failed:
            return [ConversationStyle.grayButton(L10n.string("Cancel"), action: close),
                    ConversationStyle.prominentButton(L10n.string("Try again")) { [weak self] in self?.use() }]
        case nil:
            let use = ConversationStyle.prominentButton(L10n.string("Use Reset")) { [weak self] in self?.use() }
            use.isEnabled = shown.canUse
            return [ConversationStyle.grayButton(L10n.string("Cancel"), action: close), use]
        }
    }

    private func use() {
        switch source {
        case let .account(choice, context):
            Task { await context.store.useUsageReset(choice, runtimeSelections: context.runtimeSelections) }
        case let .host(_, use):
            guard let token = hostReset?.token, !isPending else { return }
            hostReads += 1
            isPending = true
            hasFailed = false
            follow()
            Task {
                if let answer = await use(token) { hostReset = answer } else { hasFailed = true }
                isPending = false
                follow()
                if !isOpen { loadFromHost() }
            }
        }
    }

    private static func words(_ text: String, _ color: ThemeColor = WindowsTheme.text) -> TextBlock {
        let block = SettingsGroup.text(text)
        block.foreground = color.brush
        return block
    }
}
