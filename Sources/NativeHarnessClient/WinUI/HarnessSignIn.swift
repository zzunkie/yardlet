import Foundation
import Observation
import UWP
import WinUI

@MainActor
@Observable
final class HarnessSignIn {
    enum Phase: Equatable {
        case browser
        case console
        case signedIn
        case notSignedIn(String?)
        case notSignedOut

        var isRunning: Bool { self == .browser || self == .console }

        func note(for harness: HarnessKind) -> String? {
            let name = harness.displayName
            return switch self {
            case .browser: L10n.format("Finish signing in to %@ in your browser.", name)
            case .console: L10n.format("Finish signing in to %@ in the window that opened.", name)
            case let .notSignedIn(reason): reason ?? L10n.format("%@ is still not signed in.", name)
            case .notSignedOut: L10n.string("Sign-out could not be completed")
            case .signedIn: nil
            }
        }
    }

    private(set) var phases: [String: Phase] = [:]
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var running: Set<String> = []
    @ObservationIgnored private var browsers: [String: CodexBrowserSignIn] = [:]
    @ObservationIgnored private let log = QAEventLog.shared

    init(model: AppModel) {
        self.model = model
    }

    func account(_ harness: HarnessKind) -> AccountChoice? {
        let connections = model.connections
        return connections.choices(for: [harness]).first { $0.connection?.id == connections.selection[harness] }
    }

    private func target(_ harness: HarnessKind) -> AccountChoice {
        account(harness) ?? model.connections.choice(for: harness, connection: nil)
    }

    func phase(_ choice: AccountChoice) -> Phase? { phases[choice.id] }

    func newTaskAccount(_ harness: HarnessKind) -> AccountChoice { target(harness) }

    func account(ofTask id: UUID) -> AccountChoice? {
        session(id).map { model.connections.choice(for: $0.harness, connection: $0.connection) }
    }

    func otherAccount(forTask id: UUID) -> AccountChoice? {
        session(id).flatMap { model.signInRecovery(for: $0)?.other }
    }

    func move(task id: UUID, to choice: AccountChoice) {
        guard let session = session(id), let connection = choice.switchTarget else { return }
        log.write("task account: moved after a sign-in error")
        Task { await model.chooseAccount(connection, for: session) }
    }

    private func session(_ id: UUID) -> SessionRecord? { model.store.sessions.first { $0.id == id } }

    func recheckAccount(ofTask id: UUID) async {
        guard let choice = account(ofTask: id) else { return }
        await model.connections.check(choice, policy: .refresh, runtimeSelections: model.runtimeSelections)
    }

    func needsSignIn(task id: UUID) -> Bool { session(id).flatMap { model.signInRecovery(for: $0) } != nil }

    func needsSignIn(_ harness: HarnessKind) -> Bool {
        guard let choice = account(harness) else { return false }
        return choice.snapshot?.state == .signedOut && AccountListProjection.offersConnect(choice, mode: .newTask(harness))
    }

    func check(_ harness: HarnessKind) async {
        guard let choice = account(harness) else { return }
        await model.connections.check(choice, runtimeSelections: model.runtimeSelections)
    }

    func start(_ harness: HarnessKind) { start(target(harness)) }

    func start(_ choice: AccountChoice, email: String? = nil, provider: String? = nil) {
        let connection = AccountAddition.connection(signingInTo: provider, for: choice.harness, choice.connection)
        PressOnce.takes()
        perform(for: choice) { await $0.run(choice, as: connection, email: email) }
    }

    func signOut(_ choice: AccountChoice, signsInAfter: Bool = false) {
        perform(for: choice) {
            guard await $0.runSignOut(choice) else {
                if ![.openCode, .pi].contains(choice.harness) { $0.phases[choice.id] = .notSignedOut }
                return
            }
            guard signsInAfter else { return }
            await $0.run(choice, as: choice.connection, email: nil)
        }
    }

    func cancel(_ choice: AccountChoice) {
        guard PressOnce.takes(), let browser = browsers[choice.id] else { return }
        Task { await browser.cancel() }
    }

    private func perform(for choice: AccountChoice, _ work: @escaping @MainActor (HarnessSignIn) async -> Void) {
        guard running.insert(choice.id).inserted else { return }
        Task {
            await work(self)
            running.remove(choice.id)
        }
    }

    private func broker(for connection: ProviderConnection?) -> HarnessAccountBroker {
        connection.map { HarnessAccountBroker(connection: $0) }
            ?? HarnessAccountBroker(codexEnvironmentManager: model.codexEnvironmentManager)
    }

    private func isSignedIn(_ choice: AccountChoice) -> Bool {
        model.connections.snapshot(for: choice.harness, connection: choice.connection)?.state == .signedIn
    }

    private func recheck(_ choice: AccountChoice) async {
        await model.connections.check(choice, policy: .restart, rechecksSubscription: true,
                                      runtimeSelections: model.runtimeSelections)
    }

    private func runSignOut(_ choice: AccountChoice) async -> Bool {
        let harness = choice.harness
        guard let executable = model.runtimeSelections.selectedURL(for: harness),
              let command = await broker(for: choice.connection).logoutCommand(for: harness, executableURL: executable)
        else {
            phases[choice.id] = .notSignedOut
            return false
        }
        log.write("sign-out: \(harness.rawValue)")
        guard let console = try? WindowsSignInConsole.open(command) else {
            log.write("sign-out window failed")
            phases[choice.id] = .notSignedOut
            return false
        }
        while !console.hasEnded {
            try? await Task.sleep(for: .seconds(1))
            guard command.initialInput != nil, !console.hasEnded,
                  await authState(harness, as: choice.connection) == .signedOut else { continue }
            console.close()
            break
        }
        phases[choice.id] = nil
        await recheck(choice)
        log.write("sign-out ended: \(harness.rawValue)")
        return !isSignedIn(choice)
    }

    private func hasSignedIn(_ choice: AccountChoice, as connection: ProviderConnection?) async -> Bool {
        guard let connection, connection.providerID != choice.connection?.providerID else {
            await recheck(choice)
            return isSignedIn(choice)
        }
        return await authState(choice.harness, as: connection) == .signedIn
    }

    private func authState(_ harness: HarnessKind, as connection: ProviderConnection?) async -> AccountAuthState? {
        guard let descriptor = HarnessCatalog.descriptor(for: harness) else { return nil }
        let connections = model.connections
        let read = connection?.homePath == nil ? connections.beginRead(ofDefault: harness) : nil
        let snapshot = await connections.readDefault(
            descriptor, executableURL: model.runtimeSelections.selectedURL(for: harness), connection: connection, authOnly: true)
        if let read { connections.finishRead(read, with: snapshot) }
        return snapshot.state
    }

    static func phase(afterConsole exitCode: UInt32?, wasTyped: Bool, state: AccountAuthState?) -> Phase? {
        exitCode == 0 && !wasTyped && [nil, .unknown].contains(state) ? nil : .notSignedIn(nil)
    }

    private func run(_ choice: AccountChoice, as connection: ProviderConnection?, email: String?) async {
        let harness = choice.harness, id = choice.id
        guard let executable = model.runtimeSelections.selectedURL(for: harness) else {
            phases[id] = .notSignedIn(L10n.format("%@ is not available in Yardlet.", harness.displayName))
            return
        }
        log.write("sign-in: \(harness.rawValue)")
        if harness == .codex {
            let manager = choice.connection.map { $0.codexEnvironmentManager() } ?? model.codexEnvironmentManager
            let signIn = CodexBrowserSignIn(executableURL: executable, environmentManager: manager)
            browsers[id] = signIn
            phases[id] = .browser
            let outcome = await signIn.run { url in
                await MainActor.run { _ = WindowsBrowser.open(url) }
            }
            browsers[id] = nil
            switch outcome {
            case .signedIn:
                return await finish(choice)
            case .cancelled:
                phases[id] = nil
                return
            case let .failed(reason):
                log.write("sign-in failed: \(QAEventLog.masked(reason ?? ""))")
                phases[id] = .notSignedIn(reason)
                return
            case let .unavailable(reason):
                log.write("browser sign-in unavailable: \(QAEventLog.masked(reason ?? ""))")
            }
        }
        guard let command = await broker(for: connection).loginCommand(for: harness, executableURL: executable,
                                                                       email: email) else {
            phases[id] = .notSignedIn(nil)
            return
        }
        let console: WindowsSignInConsole
        do {
            console = try WindowsSignInConsole.open(command)
        } catch {
            log.write("sign-in window failed: \(QAEventLog.masked(error))")
            phases[id] = .notSignedIn(L10n.format("The sign-in window could not open: %@", error.localizedDescription))
            return
        }
        phases[id] = .console
        log.write("sign-in window opened")
        let staysOpen = [HarnessKind.pi, .antigravityCLI].contains(harness)
        while true {
            try? await Task.sleep(for: .seconds(2))
            let ended = console.hasEnded
            guard ended || staysOpen else { continue }
            if await hasSignedIn(choice, as: connection) { return await finish(choice) }
            if ended {
                let state = model.connections.snapshot(for: harness, connection: choice.connection)?.state
                phases[id] = Self.phase(afterConsole: console.exitCode, wasTyped: command.initialInput != nil, state: state)
                let code = console.exitCode.map(String.init) ?? "none"
                log.write("sign-in window ended: code \(code), account \(state?.rawValue ?? "not read")")
                return
            }
        }
    }

    private func finish(_ choice: AccountChoice) async {
        if !isSignedIn(choice) { await recheck(choice) }
        phases[choice.id] = .signedIn
        log.write("signed in: \(choice.harness.rawValue)")
    }
}

@MainActor
enum ProviderMenu {
    static func make(_ providers: [AccountAddition.Provider], chosen: String?,
                     choose: @escaping @MainActor (String) -> Void) -> MenuFlyout {
        let menu = MenuFlyout()
        for provider in providers {
            let item = ToggleMenuFlyoutItem()
            item.text = provider.title
            item.isChecked = provider.id == chosen
            item.click.addHandler { _, _ in choose(provider.id) }
            menu.items.append(item)
        }
        return menu
    }
}

@MainActor
struct ConversationSignInDoor {
    let signIn: HarnessSignIn
    let taskID: UUID
}

@MainActor
final class SignInRow {
    private enum Step { case start, cancel }

    let view: FrameworkElement
    private let words: TextBlock
    private let start: Button
    private let cancel: Button
    private let other = ConversationStyle.grayButton("") {}
    private let signIn: HarnessSignIn
    private let taskID: UUID?
    private var harness: HarnessKind?
    private var generation = 0
    private var account: AccountChoice?
    private var otherAccount: AccountChoice?
    private var isShown = false
    private var alternative: UIElement?

    init(signIn: HarnessSignIn, taskID: UUID? = nil) {
        self.signIn = signIn
        self.taskID = taskID
        let titles = (start: L10n.string("Sign in"), cancel: L10n.string("Cancel"))
        words = ConversationStyle.prose("", size: taskID == nil ? ConversationStyle.captionSize : ConversationStyle.calloutSize,
                                        tone: .secondary, selectable: false)
        if taskID == nil {
            start = Self.button(titles.start)
            cancel = Self.button(titles.cancel)
            words.verticalAlignment = .center
            words.maxWidth = 560
            view = ConversationStyle.row([words, start, cancel], shortening: 0, spacing: 10)
        } else {
            start = ConversationStyle.prominentButton(titles.start) {}
            cancel = ConversationStyle.grayButton(titles.cancel) {}
            view = words
        }
        start.click.addHandler { [weak self] _, _ in
            if let self, let account = self.account { self.signIn.start(account) }
        }
        cancel.click.addHandler { [weak self] _, _ in
            if let self, let account = self.account { self.signIn.cancel(account) }
        }
        other.click.addHandler { [weak self] _, _ in
            if let self, let taskID, let choice = self.otherAccount { self.signIn.move(task: taskID, to: choice) }
        }
        draw(isShown: false)
    }

    private static func button(_ title: String) -> Button {
        let button = Button()
        button.content = title
        button.verticalAlignment = .center
        try? AutomationProperties.setName(button, title)
        return button
    }

    static func isOffered(for message: String, harness: HarnessKind) -> Bool {
        ProviderSignIn.asksToSignIn(message) && !ProviderSignIn.needsSubscriptionPayment(message, harness: harness)
    }

    @discardableResult
    func place(in panel: StackPanel, insteadOf alternative: UIElement? = nil) -> [FrameworkElement] {
        let buttons: [FrameworkElement] = taskID == nil ? [] : [start, cancel, other]
        for part in [view] + buttons { Self.free(part) }
        for button in buttons { button.maxWidth = .infinity }
        panel.children.append(view)
        self.alternative = alternative
        alternative?.visibility = isShown ? .collapsed : .visible
        return buttons
    }

    private static func free(_ part: FrameworkElement) {
        guard let panel = part.parent as? StackPanel else { return }
        var index: UInt32 = 0
        if panel.children.indexOf(part, &index) { panel.children.removeAt(index) }
    }

    func show(_ harness: HarnessKind?) {
        guard harness != self.harness else { return }
        self.harness = harness
        follow()
        guard let harness else { return }
        Task {
            if let taskID { await signIn.recheckAccount(ofTask: taskID) } else { await signIn.check(harness) }
        }
    }

    private struct Reading {
        var account: AccountChoice
        var phase: HarnessSignIn.Phase?
        var isNeeded: Bool
        var other: AccountChoice?
    }

    private func read(_ harness: HarnessKind) -> Reading {
        let account = taskID.flatMap { signIn.account(ofTask: $0) } ?? signIn.newTaskAccount(harness)
        var phase = signIn.phase(account)
        if phase == .signedIn, account.snapshot?.state == .signedOut { phase = nil }
        guard let taskID else { return Reading(account: account, phase: phase, isNeeded: signIn.needsSignIn(harness)) }
        return Reading(account: account, phase: phase, isNeeded: signIn.needsSignIn(task: taskID),
                       other: signIn.otherAccount(forTask: taskID))
    }

    private func follow() {
        generation += 1
        let current = generation
        guard let harness else { return draw(isShown: false) }
        let reading = withObservationTracking {
            read(harness)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        account = reading.account
        offer(reading.phase == .signedIn ? nil : reading.other)
        let name = harness.displayName
        switch reading.phase {
        case nil, .notSignedOut?:
            guard reading.isNeeded else { return draw(isShown: false) }
            draw(taskID == nil ? ProviderSignIn.neededHere(harness) : "", .start)
        case .browser?:
            draw(L10n.format("Finish signing in to %@ in your browser.", name), .cancel)
        case .console?:
            draw(L10n.format("Finish signing in to %@ in the window that opened.", name))
        case .signedIn?:
            draw(L10n.format("Signed in to %@.", name))
        case let .notSignedIn(reason)?:
            draw(reason ?? L10n.format("%@ is still not signed in.", name), .start)
        }
    }

    private func offer(_ choice: AccountChoice?) {
        otherAccount = choice
        let title = choice.map { L10n.format("Continue with %@", $0.title) } ?? ""
        other.content = title
        try? AutomationProperties.setName(other, title)
    }

    private func draw(_ text: String = "", _ step: Step? = nil, isShown: Bool = true) {
        let hadKeyboard = [start, cancel].contains { $0.focusState != .unfocused }
        self.isShown = isShown
        WholeWords.show(text, in: words)
        view.visibility = text.isEmpty ? .collapsed : .visible
        start.visibility = step == .start ? .visible : .collapsed
        cancel.visibility = step == .cancel ? .visible : .collapsed
        other.visibility = isShown && otherAccount != nil ? .visible : .collapsed
        alternative?.visibility = isShown ? .collapsed : .visible
        if hadKeyboard, let step { _ = try? (step == .start ? start : cancel).focus(.programmatic) }
    }
}
