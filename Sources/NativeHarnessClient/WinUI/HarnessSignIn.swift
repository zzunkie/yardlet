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

    private(set) var phases: [HarnessKind: Phase] = [:]
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var running: Set<HarnessKind> = []
    @ObservationIgnored private var codex: CodexBrowserSignIn?
    @ObservationIgnored private let log = QAEventLog.shared

    init(model: AppModel) {
        self.model = model
    }

    func account(_ harness: HarnessKind) -> AccountChoice? {
        let connections = model.connections
        return connections.choices(for: [harness]).first { $0.connection?.id == connections.selection[harness] }
    }

    func needsSignIn(_ harness: HarnessKind) -> Bool {
        guard let choice = account(harness) else { return false }
        return choice.snapshot?.state == .signedOut && AccountListProjection.offersConnect(choice, mode: .newTask(harness))
    }

    func check(_ harness: HarnessKind) async {
        guard let choice = account(harness) else { return }
        await model.connections.check(choice, runtimeSelections: model.runtimeSelections)
    }

    func start(_ harness: HarnessKind) {
        guard running.insert(harness).inserted else { return }
        Task {
            await run(harness)
            running.remove(harness)
        }
    }

    func signOut(_ harness: HarnessKind) {
        guard running.insert(harness).inserted else { return }
        Task {
            await runSignOut(harness)
            running.remove(harness)
        }
    }

    private func runSignOut(_ harness: HarnessKind) async {
        guard let executable = model.runtimeSelections.selectedURL(for: harness),
              let command = await HarnessAccountBroker(codexEnvironmentManager: model.codexEnvironmentManager)
                .logoutCommand(for: harness, executableURL: executable) else { return }
        log.write("sign-out: \(harness.rawValue)")
        guard let console = try? WindowsSignInConsole.open(command) else {
            log.write("sign-out window failed")
            return
        }
        while !console.hasEnded { try? await Task.sleep(for: .seconds(1)) }
        phases[harness] = nil
        if let choice = account(harness) {
            await model.connections.check(choice, policy: .restart, rechecksSubscription: true,
                                          runtimeSelections: model.runtimeSelections)
        }
        log.write("sign-out ended: \(harness.rawValue)")
    }

    func cancel(_ harness: HarnessKind) {
        guard harness == .codex, let codex else { return }
        Task { await codex.cancel() }
    }

    private func run(_ harness: HarnessKind) async {
        guard let executable = model.runtimeSelections.selectedURL(for: harness) else {
            phases[harness] = .notSignedIn(L10n.format("%@ is not available in Yardlet.", harness.displayName))
            return
        }
        log.write("sign-in: \(harness.rawValue)")
        let connection = account(harness)?.connection
        if harness == .codex, connection == nil {
            let signIn = CodexBrowserSignIn(executableURL: executable, environmentManager: model.codexEnvironmentManager)
            codex = signIn
            phases[harness] = .browser
            let outcome = await signIn.run { url in
                await MainActor.run { _ = WindowsBrowser.open(url) }
            }
            codex = nil
            switch outcome {
            case .signedIn:
                return await finish(harness)
            case .cancelled:
                phases[harness] = nil
                return
            case let .failed(reason):
                log.write("sign-in failed: \(reason ?? "")")
                phases[harness] = .notSignedIn(reason)
                return
            case let .unavailable(reason):
                log.write("browser sign-in unavailable: \(reason ?? "")")
            }
        }
        let broker = connection.map { HarnessAccountBroker(connection: $0) }
            ?? HarnessAccountBroker(codexEnvironmentManager: model.codexEnvironmentManager)
        guard let command = await broker.loginCommand(for: harness, executableURL: executable) else {
            phases[harness] = .notSignedIn(nil)
            return
        }
        let console: WindowsSignInConsole
        do {
            console = try WindowsSignInConsole.open(command)
        } catch {
            log.write("sign-in window failed: \(error.localizedDescription)")
            phases[harness] = .notSignedIn(L10n.format("The sign-in window could not open: %@", error.localizedDescription))
            return
        }
        phases[harness] = .console
        log.write("sign-in window opened")
        let staysOpen = [HarnessKind.pi, .antigravityCLI].contains(harness)
        while true {
            try? await Task.sleep(for: .seconds(2))
            let ended = console.hasEnded
            guard ended || staysOpen else { continue }
            if let choice = account(harness) {
                await model.connections.check(choice, policy: .restart, rechecksSubscription: true, runtimeSelections: model.runtimeSelections)
            }
            if account(harness)?.snapshot?.state == .signedIn { return await finish(harness) }
            if ended {
                phases[harness] = .notSignedIn(nil)
                return
            }
        }
    }

    private func finish(_ harness: HarnessKind) async {
        if let choice = account(harness), choice.snapshot?.state != .signedIn {
            await model.connections.check(choice, policy: .restart, rechecksSubscription: true, runtimeSelections: model.runtimeSelections)
        }
        phases[harness] = .signedIn
        log.write("signed in: \(harness.rawValue)")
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
            (signIn.phases[harness], signIn.needsSignIn(harness))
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
