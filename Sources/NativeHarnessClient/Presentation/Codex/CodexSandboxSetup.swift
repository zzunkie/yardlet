import Foundation
import Observation

@MainActor
@Observable
final class CodexSandboxSetup {
    enum Phase: Equatable {
        case missing
        case outdated
        case settingUp(CodexSandboxMode)
        case failed(CodexSandboxMode, String?)
        case ready
    }

    struct Place {
        var home: URL
        var client: CodexSandboxClient
        var folder: URL?

        var key: String { home.standardizedFileURL.nativePath }
    }

    static let putAsideKey = "YardletCodexSandboxSetupPutAside"
    private static let refusedByPerson = "os error 1223"

    private(set) var phases: [String: Phase] = [:]
    private var putAsideHomes: Set<String>
    @ObservationIgnored private var asked: [String: CodexSandboxChoice] = [:]
    @ObservationIgnored private var looking: Set<String> = []
    @ObservationIgnored private let preferences: UserDefaults
    @ObservationIgnored private let changed: @MainActor () async -> Void
    @ObservationIgnored private let write: @MainActor (String) -> Void

    init(preferences: UserDefaults, write: @escaping @MainActor (String) -> Void = { _ in },
         changed: @escaping @MainActor () async -> Void) {
        self.preferences = preferences
        self.write = write
        self.changed = changed
        putAsideHomes = Set(preferences.stringArray(forKey: Self.putAsideKey) ?? [])
    }

    func phase(of home: URL) -> Phase? { phases[Self.key(home)] }

    func isPutAside(_ home: URL) -> Bool { putAsideHomes.contains(Self.key(home)) }

    private static func key(_ home: URL) -> String { home.standardizedFileURL.nativePath }

    func look(at place: Place) async {
        let key = place.key
        if case .settingUp = phases[key] { return }
        guard looking.insert(key).inserted else { return }
        defer { looking.remove(key) }
        let home = place.home
        let choice = await Task.detached(priority: .utility) { CodexSandboxChoice.read(home: home) }.value
        if case .settingUp = phases[key] { return }
        guard choice.mode != .unelevated else {
            asked[key] = nil
            if phases[key] != .ready { set(nil, for: key) }
            return
        }
        guard asked[key] != choice else { return }
        let readiness: CodexSandboxReadiness?
        do {
            readiness = try await place.client.readiness()
        } catch {
            return write("codex sandbox: could not ask")
        }
        if case .settingUp = phases[key] { return }
        asked[key] = choice
        write("codex sandbox: \(readiness?.rawValue ?? "not told")")
        switch readiness {
        case .notConfigured: tell(.missing, for: key)
        case .updateRequired: tell(.outdated, for: key)
        case .ready, nil: if phases[key] != .ready { set(nil, for: key) }
        }
    }

    func setUp(_ mode: CodexSandboxMode, at place: Place) async {
        let key = place.key
        if case .settingUp = phases[key] { return }
        set(.settingUp(mode), for: key)
        write("codex sandbox: setting up, \(mode.rawValue)")
        let outcome = await place.client.setUp(mode, folder: place.folder)
        asked[key] = nil
        switch outcome {
        case .ready:
            write("codex sandbox: set up")
            set(.ready, for: key)
            await changed()
        case let .failed(reason):
            write("codex sandbox: not set up")
            set(.failed(mode, Self.words(for: reason)), for: key)
        }
    }

    func putAside(_ home: URL) {
        let key = Self.key(home)
        putAsideHomes.insert(key)
        preferences.set(putAsideHomes.sorted(), forKey: Self.putAsideKey)
        guard case .failed = phases[key] else { return }
        asked[key] = nil
        set(nil, for: key)
    }

    func dismiss(_ home: URL) {
        let key = Self.key(home)
        if phases[key] == .ready { set(nil, for: key) }
    }

    private func tell(_ phase: Phase, for key: String) {
        if case .failed = phases[key] { return }
        set(phase, for: key)
    }

    private func set(_ phase: Phase?, for key: String) {
        if phases[key] != phase { phases[key] = phase }
    }

    private static func words(for reason: String?) -> String? {
        guard let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { return nil }
        return reason.contains(refusedByPerson) ? L10n.string("Windows was not given permission.") : reason
    }
}

extension CodexSandboxSetup.Phase {
    var title: String {
        switch self {
        case .missing: L10n.string("Codex's sandbox isn't set up on this PC")
        case .outdated: L10n.string("Codex's sandbox needs to be set up again")
        case .settingUp: L10n.string("Setting up Codex's sandbox…")
        case .failed: L10n.string("Codex's sandbox could not be set up")
        case .ready: L10n.string("Codex's sandbox is set up")
        }
    }

    var details: String? {
        switch self {
        case .missing:
            L10n.string("It limits what Codex's commands can reach. Without it almost every command and edit needs an approval, and an approved command can reach all of your files.")
        case .outdated:
            L10n.string("It limits what Codex's commands can reach. Its setup on this PC is missing or older than this Codex needs.")
        case let .settingUp(mode):
            mode == .elevated ? L10n.string("Windows may ask for an administrator's permission.") : nil
        case let .failed(_, reason): reason
        case .ready: L10n.string("Open tasks use it from their next message, and tasks at work once they are done.")
        }
    }

    var offers: [CodexSandboxMode] {
        switch self {
        case .missing, .outdated, .failed: [.elevated, .unelevated]
        case .settingUp, .ready: []
        }
    }
}

extension CodexSandboxMode {
    func title(after phase: CodexSandboxSetup.Phase) -> String {
        if case .failed(self, _) = phase { return L10n.string("Try Again") }
        return self == .elevated ? L10n.string("Set Up") : L10n.string("Set Up Without Administrator")
    }

    var hint: String {
        self == .elevated ? L10n.string("Windows asks once for an administrator's permission. Codex then runs commands as Windows users it makes for them.")
            : L10n.string("Needs no administrator, but holds commands back less well.")
    }
}
