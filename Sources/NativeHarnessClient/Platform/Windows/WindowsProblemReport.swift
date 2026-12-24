import Foundation

extension ProblemReport.Facts {
    @MainActor
    static func current(agents: [ProblemReport.Agent]) -> Self {
#if arch(arm64)
        let processor = "arm64"
#else
        let processor = "x64"
#endif
        let system = PrivateFeedbackContext.windowsName(ProcessInfo.processInfo.operatingSystemVersion)
        return Self(yardlet: PrivateFeedbackContext.currentApp, system: "\(system), \(processor)", agents: agents)
    }
}

@MainActor
enum WindowsProblemReport {
    nonisolated static let logFolderName = "logs"
    static weak var runtimeSelections: RuntimeSelectionStore?

    static func open(harness: HarnessKind? = nil, message: String? = nil) {
        guard let runtimeSelections else { return }
        let facts = ProblemReport.Facts.current(
            agents: ProblemReport.agents(with: harness, runtimeSelections: runtimeSelections))
        WindowsBrowser.open(ProblemReport.url(facts: facts, harness: harness, message: message))
    }

    static var logFolder: URL? {
        try? AppModel.windowsStorageRootURL().appending(path: logFolderName, directoryHint: .isDirectory)
    }
}
