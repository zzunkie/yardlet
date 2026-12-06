import Foundation

@MainActor
enum QAHarnessCheck {
    static func runIfAsked(model: AppModel) {
        guard let name = ProcessInfo.processInfo.environment["YARDLET_QA_HARNESS_CHECK"], !name.isEmpty else { return }
        let log = QAEventLog.shared
        let harness = HarnessKind(rawValue: name)
        guard let executable = model.runtimeSelections.selectedURL(for: harness) else {
            log.write("harness not found: \(name)")
            return
        }
        log.write("harness found: \(name) \(ExecutableLookup.current.nativePath(executable))")
        let codexEnvironment = model.codexEnvironmentManager
        Task {
            if harness == .codex, let values = try? await codexEnvironment?.processEnvironment().values {
                log.write("harness home: \(values["CODEX_HOME"] ?? "none")")
            }
            switch await CLIVerificationProbe(codexEnvironment: codexEnvironment).verify(harness, executable: executable) {
            case .passed: log.write("harness check: passed")
            case .failed(let reason): log.write("harness check failed: \(reason)")
            }
        }
    }
}
