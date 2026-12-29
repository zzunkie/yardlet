import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

enum SignInStep: Equatable { case copyCode, openPage, showDetails }

struct SignInOffers: Equatable {
    var code: String?
    var opensPage = false
    var details: String?
    var needsDetails = false

    var hasSteps: Bool { code != nil || opensPage || details != nil }
}

extension HarnessSignIn.Phase {
    var offers: SignInOffers? {
        switch self {
        case .browser(_?):
            return SignInOffers(opensPage: true)
        case let .inside(progress):
            guard progress.phase != .cancelled else { return nil }
            let needsDetails = progress.phase == .inputRequired
            let setsUp = needsDetails && progress.operation == .connect
            return SignInOffers(code: progress.code, opensPage: progress.page != nil,
                                details: L10n.string(setsUp ? "Continue setup" : "Show CLI details"), needsDetails: needsDetails)
        case .notSignedIn(_, hasDetails: true), .notSignedOut(hasDetails: true):
            return SignInOffers(details: L10n.string("Show CLI details"))
        default:
            return nil
        }
    }
}

@MainActor
struct SignInOffersView {
    private static let width: Double = 430
    let view = StackPanel()
    private(set) var buttons: [Button] = []

    init(_ offers: SignInOffers, showsDetails: Bool = true, perform: @escaping @MainActor (SignInStep) -> Void) {
        view.spacing = 8
        view.maxWidth = Self.width
        view.horizontalAlignment = .left
        if let code = offers.code {
            let copy = ConversationStyle.grayButton(L10n.string("Copy sign-in code")) { perform(.copyCode) }
            buttons.append(copy)
            view.children.append(Self.box(code, copy: copy))
        }
        var steps: [Button] = []
        if offers.opensPage {
            steps.append(ConversationStyle.prominentButton(L10n.string("Continue in browser")) { perform(.openPage) })
        }
        if showsDetails, let title = offers.details {
            let show: @MainActor () -> Void = { perform(.showDetails) }
            steps.append(offers.needsDetails && !offers.opensPage ? ConversationStyle.prominentButton(title, action: show)
                : ConversationStyle.grayButton(title, action: show))
        }
        guard !steps.isEmpty else { return }
        buttons += steps
        view.children.append(WrappingRow(spacing: 8, steps).view)
    }

    private static func box(_ code: String, copy: Button) -> Border {
        let words = StackPanel()
        words.spacing = 4
        words.verticalAlignment = .center
        words.children.append(ConversationStyle.prose(L10n.string("Verification code"), size: ConversationStyle.captionSize,
                                                      tone: .secondary, selectable: false))
        let shown = ConversationStyle.text(code, size: 15, semibold: true)
        shown.fontFamily = ConversationStyle.codeFont()
        words.children.append(shown)
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        row.children.append(words)
        copy.verticalAlignment = .center
        try? Grid.setColumn(copy, 1)
        row.children.append(copy)
        let box = Border()
        box.background = WindowsTheme.input.brush
        box.borderBrush = WindowsTheme.separator.brush
        box.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        box.cornerRadius = ConversationStyle.corners(SettingsStyle.rowCornerRadius)
        box.padding = Thickness(left: 12, top: 10, right: 12, bottom: 10)
        box.child = row
        return box
    }
}

enum SignInKey: CaseIterable {
    case up, down, enter

    var code: Int32 {
        switch self {
        case .up: 0x26
        case .down: 0x28
        case .enter: WindowsKeyChord.enter
        }
    }

    var title: String {
        switch self {
        case .up: L10n.string("Move up")
        case .down: L10n.string("Move down")
        case .enter: WindowsKeyChord(code).displayText
        }
    }

    var glyph: String? {
        switch self {
        case .up: ComposerParts.Glyph.arrowUp
        case .down: ComposerParts.Glyph.arrowDown
        case .enter: nil
        }
    }
}

struct SignInTerminalKeys {
    private let ways: [WindowsKeyChord]

    init(_ table: WindowsShortcutTable) {
        let chosen = table.chords(for: .toggleTerminal)
        ways = chosen.isEmpty ? WindowsShortcutTable.standard.chords(for: .toggleTerminal) : chosen
    }

    var words: String { L10n.format("Press %@ to leave the terminal.", ways.first?.displayText ?? "") }

    func leaves(_ press: TerminalKeys.Press) -> Bool { ways.contains(WindowsKeyChord(press)) }

    static func goesOn(_ press: TerminalKeys.Press) -> Bool { WindowsKeyChord(press) == WindowsKeyChord(WindowsKeyChord.tab) }

    static func belongsToDialog(_ press: TerminalKeys.Press, hasEnded: Bool) -> Bool {
        guard hasEnded, !press.control, !press.alt else { return false }
        return press.key == WindowsKeyChord.tab || press.key == WindowsKeyChord.escape
    }
}

@MainActor
final class SignInDetailsDialog {
    private static let width: Double = 720
    private static let height: Double = 340
    private static let attempts = 10
    private static let pause: Swift.Duration = .milliseconds(300)
    private let signIn: HarnessSignIn
    private let choice: AccountChoice
    private let session: WindowsSignInSession
    private let dialog = ContentDialog()
    private let state = Border()
    let title = SettingsGroup.text("", isTitle: true)
    private let grid: TerminalGridView
    private let keys = StackPanel()
    private let ways = SignInTerminalKeys(WindowsShortcutPreferences.shared.table)
    private var offers: SignInOffers?
    private var steps: [Button] = []
    private var drawn: HarnessSignIn.Phase?
    private var isOpen = true

    init(signIn: HarnessSignIn, choice: AccountChoice, session: WindowsSignInSession, root: XamlRoot) {
        self.signIn = signIn
        self.choice = choice
        self.session = session
        grid = TerminalGridView(session: session.terminal)
        grid.windowHandle = { root.contentIslandEnvironment?.appWindowId.value ?? 0 }
        grid.canOpenLink = { $0.scheme == "https" }
        grid.openLink = { _ = WindowsBrowser.open($0) }
        grid.wayOut = words
        let name = choice.harness.displayName
        let heading = session.progress.operation == .disconnect ? L10n.format("Disconnect %@", name) : L10n.format("Connect %@", name)
        make(heading, root: root)
        grid.leavesToWindow = { [weak self] press in
            guard let self else { return true }
            let hasEnded = self.session.hasEnded || self.signIn.phase(self.choice)?.takesKeys != true
            return SignInTerminalKeys.belongsToDialog(press, hasEnded: hasEnded)
        }
    }

    private var words: String { L10n.string("Type directly in the terminal. Paste with Ctrl+V.") + " " + ways.words }

    private func make(_ heading: String, root: XamlRoot) {
        let width = ContentDialog.width(Self.width, over: root)
        let content = StackPanel()
        content.spacing = 12
        content.width = width
        content.children.append(title)
        state.visibility = .collapsed
        content.children.append(state)
        let frame = Border()
        frame.height = min(Self.height, max(160, Double(root.size.height) - 380))
        frame.cornerRadius = ConversationStyle.corners(SettingsStyle.rowCornerRadius)
        frame.background = TerminalColors.background.brush
        frame.padding = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        frame.child = grid.view
        try? AutomationProperties.setName(frame, L10n.string("Interactive CLI terminal"))
        content.children.append(frame)
        content.children.append(foot())
        dialog.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, let press = TaskKeys.terminalPress(args.key.rawValue) else { return }
            if self.ways.leaves(press) {
                args.handled = true
                guard !args.keyStatus.wasKeyDown else { return }
                if TerminalGridView.isInput(args.originalSource as? Control) { self.leaveTerminal() } else { self.grid.focus() }
            } else if SignInTerminalKeys.goesOn(press), let last = self.steps.last, last.focusState != .unfocused {
                args.handled = self.passTerminal()
            }
        }
        _ = dialog.resources?.insert("ContentDialogMaxWidth", width + 48)
        dialog.title = heading
        dialog.content = content
        dialog.begins { [weak self] in self?.grid.focus() }
        dialog.opened.addHandler { [weak self] _, _ in
            if let self { self.signIn.tell([self.choice.id], from: self.title) }
        }
        dialog.place(over: root)
    }

    private func leaveTerminal() {
        let next = steps.first ?? DialogScale.part("CloseButton", of: dialog, depth: 12) as? Button
        _ = try? next?.focus(.keyboard)
    }

    private func passTerminal() -> Bool {
        let name = dialog.secondaryButtonText.isEmpty ? "CloseButton" : "SecondaryButton"
        let next = keys.visibility == .visible ? keys.children.getAt(0) as? Button
            : DialogScale.part(name, of: dialog, depth: 12) as? Button
        return (try? next?.focus(.keyboard)) == true
    }

    private func foot() -> Grid {
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        let words = SettingsGroup.text(self.words)
        words.verticalAlignment = .center
        row.children.append(words)
        keys.orientation = .horizontal
        keys.spacing = 8
        keys.verticalAlignment = .center
        for key in SignInKey.allCases {
            let button = ConversationStyle.grayButton(key.title) { [weak self] in self?.grid.tap(key.code) }
            if let glyph = key.glyph { button.content = ComposerParts.glyph(glyph, size: 12) }
            try? ToolTipService.setToolTip(button, key.title)
            button.allowFocusOnInteraction = false
            keys.children.append(button)
        }
        try? Grid.setColumn(keys, 1)
        row.children.append(keys)
        return row
    }

    private func showKeys(_ isShown: Bool) {
        guard isShown != (keys.visibility == .visible) else { return }
        let heldKeyboard = (0..<keys.children.size).contains { index in
            (keys.children.getAt(index) as? Button).map { $0.focusState != .unfocused } == true
        }
        keys.visibility = isShown ? .visible : .collapsed
        if heldKeyboard, !WindowKeyboard.waits(for: grid.view, { [weak self] in self?.grid.focus() }) { grid.focus() }
    }

    var isInWindow: Bool { dialog.xamlRoot?.content != nil }

    func show() async {
        grid.attach()
        follow()
        grid.focus()
        var isCancelled = false
        for _ in 0..<Self.attempts where isOpen {
            do {
                isCancelled = try await dialog.showAsync()?.get() == .secondary
                break
            } catch {
                try? await Task.sleep(for: Self.pause)
            }
        }
        isOpen = false
        grid.detach()
        if isCancelled { signIn.stop(choice) }
    }

    private func close() {
        isOpen = false
        try? dialog.hide()
    }

    private func follow() {
        guard isOpen else { return }
        let phase = withObservationTracking { signIn.phase(choice) } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        guard drawn == nil || phase != drawn else { return }
        drawn = phase
        guard let phase, phase != .signedIn, signIn.holds(session, for: choice) else { return close() }
        title.text = phase.note(for: choice.harness) ?? ""
        showKeys(phase.takesKeys)
        showOffers(phase.offers)
        dialog.secondaryButtonText = phase.canCancel ? L10n.string("Cancel") : ""
        dialog.closeButtonText = L10n.string(phase.isRunning ? "Hide CLI details" : "Close")
        signIn.tell([choice.id], from: title)
    }

    private func showOffers(_ next: SignInOffers?) {
        guard next != offers else { return }
        offers = next
        let keyboard = KeptKeyboard(in: state)
        let shown = next.map { offers in
            SignInOffersView(offers, showsDetails: false) { [weak self] in
                if let self { self.signIn.perform($0, for: self.choice, in: nil) }
            }
        }
        steps = shown?.buttons ?? []
        state.child = shown?.view
        state.visibility = steps.isEmpty ? .collapsed : .visible
        guard let keyboard else { return }
        let give: @MainActor () -> Void = { [weak self] in
            guard let self, self.isOpen else { return }
            if let first = self.steps.first { keyboard.restore(in: self.state, or: first) } else { self.grid.focus() }
        }
        if WindowKeyboard.mayMove(in: state, later: give) { give() }
    }
}
