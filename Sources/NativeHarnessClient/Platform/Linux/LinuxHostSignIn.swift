import Foundation

@MainActor
final class LinuxHostSignIn {
    enum Phase: String, Codable {
        case waiting
        case signedIn
        case failed
    }

    private let model: AppModel
    private var codexSignIns: [HarnessKind: CodexBrowserSignIn] = [:]
    private var phases: [HarnessKind: (phase: Phase, reason: String?)] = [:]

    init(model: AppModel) {
        self.model = model
    }

    nonisolated static func harness(named name: String) -> HarnessDescriptor? {
        HarnessCatalog.builtIns.first { $0.id.rawValue == name }
            ?? HarnessCatalog.builtIns.first { $0.executableName == name }
    }

    func account(_ harness: HarnessKind) -> AccountChoice? {
        let connections = model.connections
        return connections.choices(for: [harness]).first { $0.connection?.id == connections.selection[harness] }
    }

    func start(_ descriptor: HarnessDescriptor) async -> HostControlReply {
        let harness = descriptor.id
        guard let executable = model.runtimeSelections.selectedURL(for: harness) else {
            return .failure("\(descriptor.displayName) is not installed for this account, or not on the PATH the host found. "
                + "Install it, then restart the host.")
        }
        let connection = account(harness)?.connection
        if harness == .codex, connection == nil {
            if let reply = await startCodexDeviceCode(executable) { return reply }
        }
        let broker = connection.map { HarnessAccountBroker(connection: $0) }
            ?? HarnessAccountBroker(codexEnvironmentManager: model.codexEnvironmentManager)
        guard let command = await broker.loginCommand(for: harness, executableURL: executable) else {
            return .failure("\(descriptor.displayName) has no sign-in Yardlet can start.")
        }
        let arguments = harness == .codex && command.arguments == ["login"] ? ["login", "--device-auth"] : command.arguments
        return HostControlReply(signIn: HostSignIn(
            command: [command.executableURL.path(percentEncoded: false)] + arguments, environment: command.environment,
            message: command.startupMessage?.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private func startCodexDeviceCode(_ executable: URL) async -> HostControlReply? {
        await codexSignIns[.codex]?.cancel()
        let signIn = CodexBrowserSignIn(executableURL: executable, environmentManager: model.codexEnvironmentManager)
        codexSignIns[.codex] = signIn
        phases[.codex] = (.waiting, nil)
        let (shown, show) = AsyncStream<(URL, String)>.makeStream()
        Task {
            let outcome = await signIn.runDeviceCode { address, code in show.yield((address, code)) }
            show.finish()
            guard codexSignIns[.codex] === signIn else { return }
            codexSignIns[.codex] = nil
            switch outcome {
            case .signedIn:
                await reread(.codex)
                phases[.codex] = (.signedIn, nil)
            case let .failed(reason):
                phases[.codex] = (.failed, reason)
            case .cancelled:
                phases[.codex] = (.failed, "The sign-in was cancelled.")
            case .unavailable:
                phases[.codex] = nil
            }
        }
        for await (address, code) in shown {
            return HostControlReply(signIn: HostSignIn(address: address.absoluteString, code: code, state: .waiting))
        }
        return nil
    }

    func state(_ descriptor: HarnessDescriptor) -> HostControlReply {
        let harness = descriptor.id
        if let phase = phases[harness] {
            return HostControlReply(signIn: HostSignIn(state: phase.phase, reason: phase.reason))
        }
        return HostControlReply(signIn: HostSignIn(state: account(harness)?.snapshot?.state == .signedIn ? .signedIn : .failed))
    }

    func cancel(_ descriptor: HarnessDescriptor) async {
        guard let signIn = codexSignIns.removeValue(forKey: descriptor.id) else { return }
        phases[descriptor.id] = (.failed, "The sign-in was cancelled.")
        await signIn.cancel()
    }

    func check(_ descriptor: HarnessDescriptor) async -> HostControlReply {
        phases[descriptor.id] = nil
        await reread(descriptor.id)
        return state(descriptor)
    }

    private func reread(_ harness: HarnessKind) async {
        guard let choice = account(harness) else { return }
        await model.connections.check(choice, policy: .restart, rechecksSubscription: true, runtimeSelections: model.runtimeSelections)
    }
}

struct HostSignIn: Codable, Equatable {
    var address: String?
    var code: String?
    var command: [String]?
    var environment: [String: String]?
    var message: String?
    var state: LinuxHostSignIn.Phase?
    var reason: String?
}
