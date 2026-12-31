import Foundation
import Observation
import UWP
import WinUI

extension AppModel {
    func codexSandboxPlace(connection: ProviderConnection? = nil, folder: URL? = nil) -> CodexSandboxSetup.Place? {
        guard let runtime = runtimeSelections.knownURL(for: .codex) else { return nil }
        let manager = connection?.codexEnvironmentManager() ?? codexEnvironmentManager ?? CodexEnvironmentManager(paths: .live())
        return CodexSandboxSetup.Place(home: connection?.homePath.map { URL(filePath: $0) } ?? connections.codexDefaultHome,
                                       client: CodexSandboxClient(executableURL: runtime, environmentManager: manager),
                                       folder: folder)
    }
}

extension CodexSandboxSetup {
    private static var shared: (model: AppModel, setup: CodexSandboxSetup)?

    static func shared(model: AppModel, log: QAEventLog) -> CodexSandboxSetup? {
#if DEBUG
        guard !QABackground.isOn || ProcessInfo.processInfo.environment["YARDLET_CODEX_SANDBOX_QA"] == "1" else { return nil }
#endif
        if let shared, shared.model === model { return shared.setup }
        let setup = CodexSandboxSetup(preferences: model.preferences, write: { log.write($0) }) { [weak model] in
            await model?.harnessRuntimeChanged(.codex)
        }
        shared = (model, setup)
        return setup
    }
}

@MainActor
enum CodexSandboxNotice {
    static func content(_ phase: CodexSandboxSetup.Phase, size: Double, buttons: [FrameworkElement]) -> FrameworkElement {
        let words = StackPanel()
        words.spacing = 3
        words.children.append(ConversationStyle.prose(phase.title, size: size, semibold: true))
        if let details = phase.details {
            words.children.append(ConversationStyle.prose(details, size: size, tone: .secondary))
        }
        if !buttons.isEmpty {
            let row = WrappingRow(spacing: 8, buttons).view
            row.margin = Thickness(left: 0, top: 5, right: 0, bottom: 0)
            words.children.append(row)
        }
        return ConversationStyle.marked(mark(phase), words)
    }

    private static func mark(_ phase: CodexSandboxSetup.Phase) -> FrameworkElement {
        switch phase {
        case .settingUp: WorkingRing.view(size: 13)
        case .ready: ConversationStyle.icon("\u{E930}", size: 14, brush: SidebarStyle.green.brush)
        case .missing, .outdated, .failed: ConversationStyle.icon("\u{EA18}", size: 14, brush: ConversationStyle.orange.solid.brush)
        }
    }
}

@MainActor
final class CodexSandboxTray {
    let view = Border()
    var onLoseKeyboard: @MainActor () -> Void = {}
    private static let fontSize: Double = 12
    private let model: AppModel
    private let log: QAEventLog
    private let setup: CodexSandboxSetup?
    private var sessionID: SessionRecord.ID?
    private var shown: Shown?
    private var looked: Looked?
    private var generation = 0

    private struct Looked: Equatable {
        var session: SessionRecord.ID
        var home: String?
        var needsSandbox: Bool
    }

    private struct Shown: Equatable {
        var phase: CodexSandboxSetup.Phase
        var home: URL
    }

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        setup = CodexSandboxSetup.shared(model: model, log: log)
        ComposerTray.style(view)
        view.visibility = .collapsed
    }

    func show(_ id: SessionRecord.ID?) {
        guard setup != nil, id != sessionID else { return }
        leaveTask()
        sessionID = id
        looked = nil
        follow()
    }

    func leaveTask() {
        if let shown { setup?.dismiss(shown.home) }
    }

    func lookAgain() {
        guard looked?.needsSandbox == true, let setup, let place else { return }
        Task { await setup.look(at: place) }
    }

    private var session: SessionRecord? {
        guard let session = sessionID.flatMap({ id in model.store.sessions.first { $0.id == id } }),
              case .codex = session.harness, session.environmentScope == .native else { return nil }
        return session
    }

    private func follow() {
        generation += 1
        let current = generation
        let (next, look) = withObservationTracking { reading() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        if look != looked {
            looked = look
            lookAgain()
        }
        guard next != shown else { return }
        if (next == nil) != (shown == nil) { log.write("codex sandbox: the notice is \(next == nil ? "gone" : "shown")") }
        shown = next
        draw()
        if let phase = next?.phase { ScreenReader.say([phase.title, phase.details].compactMap(\.self).joined(separator: ". "), from: view) }
    }

    private func reading() -> (Shown?, Looked?) {
        guard let setup, let session else { return (nil, nil) }
        let needsSandbox = CodexRunLocation.restored(from: session.providerOptions).needsSandbox
        let look = Looked(session: session.id, home: session.connection?.homePath, needsSandbox: needsSandbox)
        let home = session.connection?.homePath.map { URL(filePath: $0) } ?? model.connections.codexDefaultHome
        guard let phase = setup.phase(of: home) else { return (nil, look) }
        switch phase {
        case .missing where !needsSandbox || setup.isPutAside(home), .outdated where !needsSandbox || setup.isPutAside(home),
             .failed where setup.isPutAside(home): return (nil, look)
        default: return (Shown(phase: phase, home: home), look)
        }
    }

    private var place: CodexSandboxSetup.Place? {
        session.flatMap { model.codexSandboxPlace(connection: $0.connection, folder: $0.workspaceURL) }
    }

    private func draw() {
        let held = KeptKeyboard(in: view)
        view.visibility = shown == nil ? .collapsed : .visible
        guard let shown else {
            view.child = nil
            if held != nil { onLoseKeyboard() }
            return
        }
        var buttons: [FrameworkElement] = shown.phase.offers.map { mode in
            let button = ComposerTray.button(mode.title(after: shown.phase), color: WindowsTheme.text) { [weak self] in
                self?.setUp(mode)
            }
            HoverHint.show(mode.hint, on: button)
            return button
        }
        switch shown.phase {
        case .missing, .outdated, .failed:
            buttons.append(ComposerTray.button(L10n.string("Not Now"), color: WindowsTheme.secondaryText) { [weak self] in
                self?.putAside()
            })
        case .ready:
            buttons.append(ComposerTray.button(L10n.string("Close"), color: WindowsTheme.secondaryText) { [weak self] in
                self?.setup?.dismiss(shown.home)
            })
        case .settingUp: break
        }
        let content = CodexSandboxNotice.content(shown.phase, size: Self.fontSize, buttons: buttons)
        content.margin = Thickness(left: 12, top: 9, right: 10, bottom: 8)
        view.child = content
        try? AutomationProperties.setName(view, shown.phase.title)
        if held != nil, buttons.isEmpty { return onLoseKeyboard() }
        held?.restore(in: view)
    }

    private func setUp(_ mode: CodexSandboxMode) {
        guard let setup, let place else { return }
        Task { await setup.setUp(mode, at: place) }
    }

    private func putAside() {
        guard let shown else { return }
        log.write("codex sandbox: put aside")
        setup?.putAside(shown.home)
    }
}
