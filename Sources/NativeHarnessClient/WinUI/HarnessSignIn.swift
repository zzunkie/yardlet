import Foundation
import Observation
import UWP
import WinUI

@MainActor
@Observable
final class HarnessSignIn {
    enum Phase: Equatable {
        case browser(URL?)
        case console
        case inside(SignInProgress)
        case signedIn
        case notSignedIn(String?, hasDetails: Bool = false)
        case notSignedOut(hasDetails: Bool = false)

        static var notCompleted: String { L10n.string("Connection could not be completed") }

        var isRunning: Bool {
            switch self {
            case .browser, .console, .inside: true
            case .signedIn, .notSignedIn, .notSignedOut: false
            }
        }

        var page: URL? {
            switch self {
            case let .browser(page): page
            case let .inside(progress): progress.page
            default: nil
            }
        }

        var canCancel: Bool {
            switch self {
            case .browser: true
            case let .inside(progress): progress.phase != .cancelled
            default: false
            }
        }

        var isBeingCancelled: Bool {
            if case let .inside(progress) = self { progress.phase == .cancelled } else { false }
        }

        var takesKeys: Bool {
            if case let .inside(progress) = self { progress.phase != .cancelled } else { false }
        }

        func note(for harness: HarnessKind) -> String? {
            let name = harness.displayName
            return switch self {
            case .browser: L10n.format("Finish signing in to %@ in your browser.", name)
            case .console: L10n.format("Finish signing in to %@ in the window that opened.", name)
            case let .inside(progress): progress.title
            case let .notSignedIn(reason, _): reason ?? L10n.format("%@ is still not signed in.", name)
            case .notSignedOut: L10n.string("Sign-out could not be completed")
            case .signedIn: nil
            }
        }
    }

    enum Next { case nothing, offersUse, uses }

    private struct NewTaskAccount: Equatable {
        var connectionID: String?
        var isAutomatic: Bool
    }

    private(set) var phases: [String: Phase] = [:] {
        didSet { listen(to: oldValue) }
    }
    var shownPhases: [String: Phase] { phases.filter { !isOutdated($0.value, of: $0.key) } }
    private(set) var offered: Set<String> = []
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var running: Set<String> = []
    @ObservationIgnored private var begun: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var browsers: [String: CodexBrowserSignIn] = [:]
    @ObservationIgnored private var sessions: [String: WindowsSignInSession] = [:]
    @ObservationIgnored private var cancelled: Set<String> = []
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var roots: [String: XamlRoot] = [:]
    @ObservationIgnored private var keyboards: [String: KeyboardPromise] = [:]
    @ObservationIgnored private var details: SignInDetailsDialog?
    @ObservationIgnored private var choices: [String: AccountChoice] = [:]
    @ObservationIgnored private var leftSignedOut: Set<String> = []
    @ObservationIgnored private var voice = SignInVoice()
    @ObservationIgnored private var places: [String: [FrameworkElement]] = [:]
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

    func phase(_ choice: AccountChoice) -> Phase? {
        phases[choice.id].flatMap { isOutdated($0, of: choice.id) ? nil : $0 }
    }

    private func isOutdated(_ phase: Phase, of id: String) -> Bool {
        guard case .notSignedIn = phase, leftSignedOut.contains(id), let choice = choices[id] else { return false }
        return hasLogin(choice)
    }

    static let holdsRestartFor: Duration = .seconds(10 * 60)

    static func holdsRestart(_ phase: Phase, begun: ContinuousClock.Instant?, at time: ContinuousClock.Instant = .now) -> Bool {
        phase.isRunning && begun.map { time - $0 < holdsRestartFor } == true
    }

    static func pause(_ usual: Duration, begun: ContinuousClock.Instant?, at time: ContinuousClock.Instant = .now) -> Duration {
        begun.map { time - $0 >= holdsRestartFor } == true ? .seconds(60) : usual
    }

    var holdsRestart: Bool { phases.contains { Self.holdsRestart($0.value, begun: begun[$0.key]) } }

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

    func start(_ choice: AccountChoice, email: String? = nil, provider: String? = nil, then next: Next = .nothing,
               in root: XamlRoot?) {
        let connection = AccountAddition.connection(signingInTo: provider, for: choice.harness, choice.connection)
        let before = newTasksAccount(choice.harness)
        PressOnce.takes()
        perform(for: choice, in: root) {
            await $0.run(choice, as: connection, email: email)
            await $0.go(on: next, with: choice, before: before)
        }
    }

    func signOut(_ choice: AccountChoice, signsInAfter: Bool = false, in root: XamlRoot?) {
        let before = newTasksAccount(choice.harness)
        perform(for: choice, in: root) {
            guard await $0.runSignOut(choice), signsInAfter else { return }
            await $0.run(choice, as: choice.connection, email: nil)
            await $0.go(on: .offersUse, with: choice, before: before)
        }
    }

    private func newTasksAccount(_ harness: HarnessKind) -> NewTaskAccount {
        NewTaskAccount(connectionID: model.connections.selection[harness],
                       isAutomatic: !model.connections.chosenNewTaskAccounts.contains(harness))
    }

    private func go(on next: Next, with choice: AccountChoice, before: NewTaskAccount) async {
        guard next != .nothing, phases[choice.id] == .signedIn else { return }
        let isSame = { @MainActor in self.newTasksAccount(choice.harness) == before }
        guard next == .uses, isSame() else {
            offered.insert(choice.id)
            return
        }
        if !model.connections.startsNewTasksAutomatically(for: choice.harness) { await use(choice, while: isSame) }
    }

    func use(_ choice: AccountChoice, while isWanted: @MainActor () -> Bool = { true }) async {
        offered.remove(choice.id)
        let isUsed = await AccountAddition.use(choice, in: model.connections, runtimeSelections: model.runtimeSelections,
                                               while: isWanted)
        log.write("signed-in account \(isUsed ? "used" : "gone"): \(choice.harness.rawValue)")
    }

    func withdrawOffers() {
        if !offered.isEmpty { offered = [] }
    }

    func cancel(_ choice: AccountChoice) {
        if PressOnce.takes() { stop(choice) }
    }

    func stop(_ choice: AccountChoice) {
        let id = choice.id
        if let browser = browsers[id] {
            Task { await browser.cancel() }
            return
        }
        guard case var .inside(progress)? = phases[id], progress.phase != .cancelled else { return }
        cancelled.insert(id)
        progress.phase = .cancelled
        phases[id] = .inside(progress)
        log.write("sign-in cancelled: \(choice.harness.rawValue)")
        if let session = sessions[id] { Task { await session.close() } }
    }

    func perform(_ step: SignInStep, for choice: AccountChoice, in root: XamlRoot?) {
        switch step {
        case .copyCode:
            guard case let .inside(progress)? = phases[choice.id], let code = progress.code else { return }
            _ = ConversationStyle.copy(code)
        case .openPage:
            guard PressOnce.takes(), let page = phases[choice.id]?.page else { return }
            WindowsBrowser.open(page)
        case .showDetails:
            showDetails(choice, in: root ?? roots[choice.id])
        }
    }

    private var showsDetails: Bool { details?.isInWindow == true }

    private func showDetails(_ choice: AccountChoice, in root: XamlRoot?) {
        guard !showsDetails, let root, root.content != nil, let session = sessions[choice.id] else { return }
        let dialog = SignInDetailsDialog(signIn: self, choice: choice, session: session, root: root)
        details = dialog
        log.write("sign-in details: shown")
        Task {
            await dialog.show()
            if details === dialog { details = nil }
            tellWaiting()
            if case let .inside(progress)? = phases[choice.id] { show(progress, of: choice) }
        }
    }

    private func listen(to old: [String: Phase]) {
        for (id, choice) in choices where old[id] != phases[id] {
            if case .notSignedIn? = phases[id], !hasLogin(choice) { leftSignedOut.insert(id) } else { leftSignedOut.remove(id) }
            voice.follow(id, phases[id], after: old[id], of: choice.harness)
            if !voice.waits(id) { places[id] = nil }
        }
    }

    func tell(_ ids: [String], from place: FrameworkElement) {
        let mayTell = !showsDetails || details?.title == place
        for id in ids where voice.waits(id) && phases[id].map({ !isOutdated($0, of: id) }) != false {
            if mayTell, place.isLoaded, ScreenReader.isInFront(place), let words = voice.take(id) {
                places[id] = nil
                ScreenReader.say(words, from: place)
            } else if places[id]?.contains(where: { $0 == place }) != true {
                places[id, default: []].append(place)
            }
        }
    }

    func tellWaiting() {
        for (id, elements) in places {
            if !voice.waits(id) { places[id] = nil }
            for place in elements { tell([id], from: place) }
        }
    }

    func holds(_ session: WindowsSignInSession, for choice: AccountChoice) -> Bool { sessions[choice.id] === session }

    private func show(_ progress: SignInProgress, of choice: AccountChoice) {
        let id = choice.id
        guard !cancelled.contains(id) else { return }
        if phases[id] != .inside(progress) { phases[id] = .inside(progress) }
        guard progress.asksForTyping, !showsDetails, asked.insert(id).inserted, WindowKeyboard.holds(keyboards[id]) else { return }
        showDetails(choice, in: roots[id])
    }

    private func perform(for choice: AccountChoice, in root: XamlRoot?,
                         _ work: @escaping @MainActor (HarnessSignIn) async -> Void) {
        guard running.insert(choice.id).inserted else { return }
        begun[choice.id] = .now
        choices[choice.id] = choice
        roots[choice.id] = root
        keyboards[choice.id] = WindowKeyboard.promise()
        Task {
            await work(self)
            running.remove(choice.id)
            begun[choice.id] = nil
            roots[choice.id] = nil
            keyboards[choice.id] = nil
        }
    }

    private enum Place {
        case inside(WindowsSignInSession)
        case window(WindowsSignInConsole)

        @MainActor var hasEnded: Bool {
            switch self {
            case let .inside(session): session.hasEnded
            case let .window(console): console.hasEnded
            }
        }

        @MainActor var exitCode: UInt32? {
            switch self {
            case let .inside(session): session.exitCode
            case let .window(console): console.exitCode
            }
        }

        @MainActor func close() async {
            switch self {
            case let .inside(session): await session.close()
            case let .window(console): console.close()
            }
        }
    }

    private enum Ending { case ended, done, cancelled }

    private func begin(_ choice: AccountChoice, _ operation: AccountConnectionOperation) {
        let id = choice.id
        sessions[id] = nil
        cancelled.remove(id)
        asked.remove(id)
        phases[id] = .inside(SignInProgress(operation: operation))
    }

    private func open(_ command: AccountInteractiveCommand, for choice: AccountChoice) async throws -> Place {
        let id = choice.id
        do {
            let session = try await WindowsSignInSession.open(command)
            sessions[id] = session
            session.onChange = { [weak self] in self?.show($0, of: choice) }
            show(session.progress, of: choice)
            return .inside(session)
        } catch {
            guard !cancelled.contains(id) else { throw error }
            log.write("sign-in inside Yardlet failed: \(QAEventLog.masked(error))")
            let console = try WindowsSignInConsole.open(command)
            phases[id] = command.operation == .connect ? .console : nil
            return .window(console)
        }
    }

    private func follow(_ place: Place, of choice: AccountChoice, every pause: Duration,
                        until isDone: (@MainActor () async -> Bool)?) async -> Ending {
        var next = ContinuousClock.now + pause
        while true {
            if cancelled.contains(choice.id) {
                await place.close()
                return .cancelled
            }
            if place.hasEnded { return .ended }
            if let isDone, ContinuousClock.now >= next, !WindowsSight.shared.isAway {
                if await isDone(), !cancelled.contains(choice.id) {
                    await place.close()
                    return .done
                }
                next = .now + Self.pause(pause, begun: begun[choice.id])
            } else {
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func endCancelled(_ choice: AccountChoice) {
        sessions[choice.id] = nil
        cancelled.remove(choice.id)
        phases[choice.id] = nil
        Task { await recheck(choice, signedIn: false) }
    }

    private func hasDetails(_ choice: AccountChoice) -> Bool { sessions[choice.id]?.hasWords == true }

    private func broker(for connection: ProviderConnection?) -> HarnessAccountBroker {
        connection.map { HarnessAccountBroker(connection: $0) }
            ?? HarnessAccountBroker(codexEnvironmentManager: model.codexEnvironmentManager)
    }

    private func hasLogin(_ choice: AccountChoice) -> Bool { [.signedIn, .paymentRequired].contains(state(of: choice)) }

    private func state(of choice: AccountChoice) -> AccountAuthState? {
        model.connections.snapshot(for: choice.harness, connection: choice.connection)?.state
    }

    private func recheck(_ choice: AccountChoice, signedIn: Bool = true) async {
        await model.connections.check(choice, policy: .restart, rechecksSubscription: signedIn,
                                      runtimeSelections: model.runtimeSelections)
    }

    private func runSignOut(_ choice: AccountChoice) async -> Bool {
        let harness = choice.harness, id = choice.id
        begin(choice, .disconnect)
        guard let executable = model.runtimeSelections.selectedURL(for: harness),
              let command = await broker(for: choice.connection).logoutCommand(for: harness, executableURL: executable)
        else {
            phases[id] = .notSignedOut()
            return false
        }
        guard !cancelled.contains(id) else {
            endCancelled(choice)
            return false
        }
        log.write("sign-out: \(harness.rawValue)")
        let place: Place
        do {
            place = try await open(command, for: choice)
        } catch {
            guard !cancelled.contains(id) else {
                endCancelled(choice)
                return false
            }
            log.write("sign-out window failed")
            phases[id] = .notSignedOut()
            return false
        }
        var isSignedOut: (@MainActor () async -> Bool)?
        if command.initialInput != nil {
            isSignedOut = { [weak self] in await self?.authState(harness, as: choice.connection) == .signedOut }
        }
        guard await follow(place, of: choice, every: .seconds(1), until: isSignedOut) != .cancelled else {
            endCancelled(choice)
            return false
        }
        await recheck(choice, signedIn: false)
        log.write("sign-out ended: \(harness.rawValue)")
        guard !cancelled.contains(id) else {
            endCancelled(choice)
            return false
        }
        let isDone = !hasLogin(choice)
        phases[id] = isDone || [.openCode, .pi].contains(harness) ? nil : .notSignedOut(hasDetails: hasDetails(choice))
        if phases[id] == nil { sessions[id] = nil }
        return isDone
    }

    private func hasSignedIn(_ choice: AccountChoice, as connection: ProviderConnection?) async -> Bool {
        guard let connection, connection.providerID != choice.connection?.providerID else {
            await recheck(choice)
            return hasLogin(choice)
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
        let wasSignedIn = hasLogin(choice)
        begin(choice, .connect)
        if harness == .codex {
            let manager = choice.connection.map { $0.codexEnvironmentManager() } ?? model.codexEnvironmentManager
            let signIn = CodexBrowserSignIn(executableURL: executable, environmentManager: manager)
            browsers[id] = signIn
            phases[id] = .browser(nil)
            let outcome = await signIn.run { url in
                await MainActor.run {
                    if case .browser? = self.phases[id] { self.phases[id] = .browser(url) }
                    WindowsBrowser.open(url)
                }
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
                begin(choice, .connect)
            }
        }
        guard let command = await broker(for: connection).loginCommand(for: harness, executableURL: executable,
                                                                       email: email) else {
            phases[id] = .notSignedIn(nil)
            return
        }
        guard !cancelled.contains(id) else { return endCancelled(choice) }
        let place: Place
        do {
            place = try await open(command, for: choice)
        } catch {
            guard !cancelled.contains(id) else { return endCancelled(choice) }
            log.write("sign-in window failed: \(QAEventLog.masked(error))")
            phases[id] = .notSignedIn(L10n.format("The sign-in window could not open: %@", error.localizedDescription))
            return
        }
        log.write("sign-in opened")
        var isDone: (@MainActor () async -> Bool)?
        if await waitsForAccount(choice, as: connection) {
            isDone = { [weak self] in await self?.hasSignedIn(choice, as: connection) == true }
        }
        let ending = await follow(place, of: choice, every: .seconds(2), until: isDone)
        guard ending != .cancelled else { return endCancelled(choice) }
        if ending == .done { return await finish(choice) }
        if wasSignedIn, !Self.staysOpen(choice.harness), case let .inside(session) = place, let code = session.exitCode, code != 0 {
            log.write("sign-in ended: code \(code), account signed in before")
            phases[id] = .notSignedIn(Phase.notCompleted, hasDetails: hasDetails(choice))
            return
        }
        if await hasSignedIn(choice, as: connection) { return await finish(choice) }
        let state = model.connections.snapshot(for: harness, connection: choice.connection)?.state
        let ended = Self.phase(afterConsole: place.exitCode, wasTyped: command.initialInput != nil, state: state)
        phases[id] = ended.map { _ in .notSignedIn(nil, hasDetails: hasDetails(choice)) }
        if ended == nil { sessions[id] = nil }
        let code = place.exitCode.map(String.init) ?? "none"
        log.write("sign-in ended: code \(code), account \(state?.rawValue ?? "not read")")
    }

    static func staysOpen(_ harness: HarnessKind) -> Bool { [.pi, .antigravityCLI].contains(harness) }

    private func waitsForAccount(_ choice: AccountChoice, as connection: ProviderConnection?) async -> Bool {
        guard Self.staysOpen(choice.harness) else { return false }
        if connection?.providerID == choice.connection?.providerID, choice.snapshot?.state == .signedOut { return true }
        return await !hasSignedIn(choice, as: connection)
    }

    private func finish(_ choice: AccountChoice) async {
        if !hasLogin(choice) { await recheck(choice) }
        sessions[choice.id] = nil
        phases[choice.id] = .signedIn
        log.write("signed in: \(choice.harness.rawValue)")
    }
}

@MainActor
enum ProviderMenu {
    static func make(_ providers: [AccountAddition.Provider], chosen: String?,
                     choose: @escaping @MainActor (String) -> Void) -> MenuFlyout {
        let menu = DesignMenus.menu(of: .settingsLook)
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
    private let other = ConversationMessages.cardButton("") {}
    private let steps: [(step: SignInStep, button: Button)]
    private let signIn: HarnessSignIn
    private let taskID: UUID?
    private var harness: HarnessKind?
    private var generation = 0
    private var account: AccountChoice?
    private var otherAccount: AccountChoice?
    private var isShown = false
    private var alternative: UIElement?
    private var offers: SignInOffers?

    init(signIn: HarnessSignIn, taskID: UUID? = nil) {
        self.signIn = signIn
        self.taskID = taskID
        let titles = (start: L10n.string("Sign in"), cancel: L10n.string("Cancel"))
        let offered: [(step: SignInStep, title: String)] = [
            (.copyCode, L10n.string("Copy sign-in code")), (.openPage, L10n.string("Continue in browser")),
            (.showDetails, L10n.string("Show CLI details"))
        ]
        steps = offered.map { offer in
            (offer.step, taskID == nil ? Self.button(offer.title) : ConversationMessages.cardButton(offer.title) {})
        }
        words = ConversationStyle.prose("", size: taskID == nil ? ConversationStyle.captionSize : ConversationStyle.calloutSize,
                                        tone: .secondary, selectable: false)
        if taskID == nil {
            start = Self.button(titles.start)
            cancel = Self.button(titles.cancel)
            words.verticalAlignment = .center
            words.maxWidth = 560
            let content = StackPanel()
            content.spacing = 8
            content.children.append(ConversationStyle.row([words, start, cancel], shortening: 0, spacing: 10))
            content.children.append(WrappingRow(spacing: 8, steps.map(\.button)).view)
            view = content
        } else {
            start = ConversationMessages.cardButton(titles.start, isMain: true) {}
            cancel = ConversationMessages.cardButton(titles.cancel) {}
            let holder = Border()
            holder.child = words
            view = holder
        }
        KeyboardRest.prepare(view)
        start.click.addHandler { [weak self] _, _ in
            if let self, let account = self.account { self.signIn.start(account, in: self.view.xamlRoot) }
        }
        cancel.click.addHandler { [weak self] _, _ in
            if let self, let account = self.account { self.signIn.cancel(account) }
        }
        for (step, button) in steps {
            button.click.addHandler { [weak self] _, _ in
                if let self, let account = self.account { self.signIn.perform(step, for: account, in: self.view.xamlRoot) }
            }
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
        let buttons: [FrameworkElement] = taskID == nil ? [] : [start] + steps.map(\.button) + [cancel, other]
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
        offers = reading.phase?.offers
        switch reading.phase {
        case nil, .notSignedOut?:
            guard reading.isNeeded else { return draw(isShown: false) }
            draw(taskID == nil ? ProviderSignIn.neededHere(harness) : "", .start)
        case .browser?:
            draw(L10n.format("Finish signing in to %@ in your browser.", name), .cancel)
        case .console?:
            draw(L10n.format("Finish signing in to %@ in the window that opened.", name))
        case let .inside(progress)?:
            let code = progress.code.map { L10n.string("Verification code") + ": " + $0 }
            draw([progress.title, code].compactMap(\.self).joined(separator: " · "), progress.phase == .cancelled ? nil : .cancel)
        case .signedIn?:
            draw(L10n.format("Signed in to %@.", name))
        case let .notSignedIn(reason, _)?:
            draw(reason ?? L10n.format("%@ is still not signed in.", name), .start)
        }
        signIn.tell([reading.account.id], from: words)
    }

    private func offer(_ choice: AccountChoice?) {
        otherAccount = choice
        let title = choice.map { L10n.format("Continue with %@", $0.title) } ?? ""
        if ConversationStyle.look.isDesign { other.content = DesignParts.words(title) } else { other.content = title }
        try? AutomationProperties.setName(other, title)
    }

    private func draw(_ text: String = "", _ step: Step? = nil, isShown: Bool = true) {
        let hadKeyboard = [start, cancel].contains { $0.focusState != .unfocused } || KeyboardRest.has(view)
        let pressed = steps.first { $0.button.focusState != .unfocused }?.button
        self.isShown = isShown
        WholeWords.show(text, in: words)
        view.visibility = text.isEmpty ? .collapsed : .visible
        start.visibility = step == .start ? .visible : .collapsed
        cancel.visibility = step == .cancel ? .visible : .collapsed
        for (step, button) in steps {
            let isOffered = switch step {
            case .copyCode: offers?.code != nil
            case .openPage: offers?.opensPage == true
            case .showDetails: offers?.details != nil
            }
            button.visibility = isShown && isOffered ? .visible : .collapsed
        }
        other.visibility = isShown && otherAccount != nil ? .visible : .collapsed
        alternative?.visibility = isShown ? .collapsed : .visible
        guard hadKeyboard || pressed?.visibility == .collapsed else { return }
        if let step {
            WindowKeyboard.give(to: step == .start ? start : cancel)
        } else if view.visibility == .visible, !KeyboardRest.has(view) {
            KeyboardRest.take(in: view)
        }
    }
}
