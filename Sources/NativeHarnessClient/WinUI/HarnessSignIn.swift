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

    func phase(_ harness: HarnessKind) -> Phase? { phases[target(harness).id] }

    func needsSignIn(_ harness: HarnessKind) -> Bool {
        guard let choice = account(harness) else { return false }
        return choice.snapshot?.state == .signedOut && AccountListProjection.offersConnect(choice, mode: .newTask(harness))
    }

    func check(_ harness: HarnessKind) async {
        guard let choice = account(harness) else { return }
        await model.connections.check(choice, runtimeSelections: model.runtimeSelections)
    }

    func start(_ harness: HarnessKind) { start(target(harness)) }

    func start(_ choice: AccountChoice, email: String? = nil) {
        perform(for: choice) { await $0.run(choice, email: email) }
    }

    func signOut(_ choice: AccountChoice, signsInAfter: Bool = false) {
        perform(for: choice) {
            guard await $0.runSignOut(choice), signsInAfter else { return }
            await $0.run(choice, email: nil)
        }
    }

    func cancel(_ harness: HarnessKind) { cancel(target(harness)) }

    func cancel(_ choice: AccountChoice) {
        guard let browser = browsers[choice.id] else { return }
        Task { await browser.cancel() }
    }

    private func perform(for choice: AccountChoice, _ work: @escaping @MainActor (HarnessSignIn) async -> Void) {
        guard running.insert(choice.id).inserted else { return }
        Task {
            await work(self)
            running.remove(choice.id)
        }
    }

    private func broker(for choice: AccountChoice) -> HarnessAccountBroker {
        choice.connection.map { HarnessAccountBroker(connection: $0) }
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
              let command = await broker(for: choice).logoutCommand(for: harness, executableURL: executable) else { return false }
        log.write("sign-out: \(harness.rawValue)")
        guard let console = try? WindowsSignInConsole.open(command) else {
            log.write("sign-out window failed")
            return false
        }
        while !console.hasEnded { try? await Task.sleep(for: .seconds(1)) }
        phases[choice.id] = nil
        await recheck(choice)
        log.write("sign-out ended: \(harness.rawValue)")
        return !isSignedIn(choice)
    }

    private func run(_ choice: AccountChoice, email: String?) async {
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
                log.write("sign-in failed: \(reason ?? "")")
                phases[id] = .notSignedIn(reason)
                return
            case let .unavailable(reason):
                log.write("browser sign-in unavailable: \(reason ?? "")")
            }
        }
        guard let command = await broker(for: choice).loginCommand(for: harness, executableURL: executable, email: email) else {
            phases[id] = .notSignedIn(nil)
            return
        }
        let console: WindowsSignInConsole
        do {
            console = try WindowsSignInConsole.open(command)
        } catch {
            log.write("sign-in window failed: \(error.localizedDescription)")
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
            await recheck(choice)
            if isSignedIn(choice) { return await finish(choice) }
            if ended {
                phases[id] = .notSignedIn(nil)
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
final class SignInRow {
    let view = StackPanel()
    private let words = TextBlock()
    private let button = Button()
    private let signIn: HarnessSignIn
    private let offersAlways: Bool
    private var harness: HarnessKind?
    private var generation = 0
    private var action: (() -> Void)?
    private var host: StackPanel?

    init(signIn: HarnessSignIn, offersAlways: Bool = false, inline: Bool = false) {
        self.signIn = signIn
        self.offersAlways = offersAlways
        view.spacing = inline ? 10 : 8
        view.visibility = .collapsed
        words.textWrapping = .wrap
        if inline {
            view.orientation = .horizontal
            words.fontSize = 12
            words.foreground = WindowsTheme.secondaryText.brush
            words.verticalAlignment = .center
            words.maxWidth = 560
            button.verticalAlignment = .center
        } else {
            words.opacity = 0.75
        }
        view.children.append(words)
        button.click.addHandler { [weak self] _, _ in self?.action?() }
        view.children.append(button)
    }

    func place(in panel: StackPanel) {
        if let host {
            var index: UInt32 = 0
            if host.children.indexOf(view, &index) { host.children.removeAt(index) }
        }
        panel.children.append(view)
        host = panel
    }

    func show(_ harness: HarnessKind?) {
        guard harness != self.harness else { return }
        self.harness = harness
        follow()
        if let harness { Task { await signIn.check(harness) } }
    }

    private func follow() {
        generation += 1
        let current = generation
        guard let harness else {
            view.visibility = .collapsed
            return
        }
        let (phase, needsSignIn) = withObservationTracking {
            (signIn.phase(harness), signIn.needsSignIn(harness))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        let name = harness.displayName
        switch phase {
        case nil:
            guard needsSignIn || offersAlways else {
                view.visibility = .collapsed
                return
            }
            present(ProviderSignIn.neededHere(harness), button: L10n.string("Sign in")) { [weak self] in
                self?.signIn.start(harness)
            }
        case .browser?:
            present(L10n.format("Finish signing in to %@ in your browser.", name), button: L10n.string("Cancel")) {
                [weak self] in self?.signIn.cancel(harness)
            }
        case .console?:
            present(L10n.format("Finish signing in to %@ in the window that opened.", name), button: nil, action: nil)
        case .signedIn?:
            present(L10n.format("Signed in to %@.", name), button: nil, action: nil)
        case let .notSignedIn(reason)?:
            present(reason ?? L10n.format("%@ is still not signed in.", name), button: L10n.string("Sign in")) {
                [weak self] in self?.signIn.start(harness)
            }
        }
    }

    private func present(_ text: String, button title: String?, action: (() -> Void)?) {
        words.text = text
        button.content = title ?? ""
        button.visibility = title == nil ? .collapsed : .visible
        try? AutomationProperties.setName(button, title ?? "")
        self.action = action
        view.visibility = .visible
    }
}
