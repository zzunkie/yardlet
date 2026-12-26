import AppKit
import SwiftUI

extension ProblemReport.Facts {
    static func current(agents: [ProblemReport.Agent]) -> Self {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = [info["CFBundleShortVersionString"] as? String,
                       (info["CFBundleVersion"] as? String).map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        let commit = (info["YardletSourceCommit"] as? String).map { "commit \($0)" }
        let yardlet = [version.isEmpty ? "development build" : version, commit].compactMap { $0 }.joined(separator: ", ")

        let system = ProcessInfo.processInfo.operatingSystemVersion
        var macOS = "macOS \(system.majorVersion).\(system.minorVersion)" + (system.patchVersion > 0 ? ".\(system.patchVersion)" : "")
        if let build = sysctlString("kern.osversion") { macOS += " (\(build))" }

        let processor = sysctlInt("hw.optional.arm64") == 1 ? "Apple silicon" : "Intel"
        return Self(yardlet: yardlet, system: "\(macOS), \(processor)", agents: agents)
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func sysctlInt(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }
}

struct YardletReportProblemAction: Equatable {
    let report: @MainActor (_ harness: HarnessKind?, _ message: String?) -> Void

    @MainActor func callAsFunction(harness: HarnessKind? = nil, message: String? = nil) { report(harness, message) }

    static func == (lhs: Self, rhs: Self) -> Bool { true }

    @MainActor
    static func opening(runtimeSelections: RuntimeSelectionStore) -> Self {
        Self { harness, message in
            let facts = ProblemReport.Facts.current(
                agents: ProblemReport.agents(with: harness, runtimeSelections: runtimeSelections))
            OutsideBrowser.open(ProblemReport.url(facts: facts, harness: harness, message: message))
        }
    }
}

private struct YardletReportProblemKey: EnvironmentKey {
    static let defaultValue: YardletReportProblemAction? = nil
}

extension EnvironmentValues {
    var yardletReportProblem: YardletReportProblemAction? {
        get { self[YardletReportProblemKey.self] }
        set { self[YardletReportProblemKey.self] = newValue }
    }
}

@MainActor
enum DiagnosticLogFolders {
    private static var folders: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appending(path: YardletProduct.storageDirectoryName).appending(path: "logs", directoryHint: .isDirectory),
                home.appending(path: "Library/Logs/Yardlet", directoryHint: .isDirectory)]
    }

    static func show() {
        guard !QABackground.isOn else { return }
        let existing = folders.filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        guard !existing.isEmpty else {
            let alert = NSAlert()
            alert.messageText = L10n.string("Yardlet has not written any diagnostic logs yet.")
            alert.informativeText = L10n.string("They appear in ~/.yardlet/logs and ~/Library/Logs/Yardlet once something is recorded.")
            alert.runModal()
            return
        }
        existing.forEach { NSWorkspace.shared.open($0) }
    }
}

struct YardletHelpCommands: Commands {
    let report: YardletReportProblemAction
    var sendFeedback: YardletSendFeedbackAction?

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button(L10n.string("Yardlet Help")) { NSWorkspace.shared.open(YardletProduct.helpURL) }
                .keyboardShortcut(MacShortcut.help.menuBinding)
            Divider()
            if let sendFeedback {
                Button(L10n.string("Send Feedback…")) { sendFeedback(.feedback(surface: .other)) }
            }
            Button(L10n.string("Report a Problem…")) { report() }
            Button(L10n.string("Show Diagnostic Logs")) { DiagnosticLogFolders.show() }
        }
    }
}
