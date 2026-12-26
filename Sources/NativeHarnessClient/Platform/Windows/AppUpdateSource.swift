import Foundation

enum AppUpdateOutcome: Equatable, Sendable {
    case none
    case downloaded(String)
    case failed(String)

    var note: String {
        switch self {
        case .none: "none"
        case let .downloaded(version): "downloaded \(version)"
        case let .failed(reason): "failed: \(QAEventLog.masked(reason))"
        }
    }

    static func words(for reason: String) -> String {
        let text = reason.lowercased()
        if text.contains("os error 112)") { return L10n.string("There isn't enough space on the disk.") }
        if text.contains("expected value at line") || text.contains("eof while parsing") {
            return L10n.string("The server's answer couldn't be read.")
        }
        return ConnectionWords.of(reason)
            ?? reason.replacingOccurrences(of: #"https?://[^\s)]+"#, with: "…", options: .regularExpression)
    }
}

enum AppUpdateRestart: Equatable, Sendable {
    case none
    case whileWatched
    case unattended
}

protocol AppUpdateSource: AnyObject, Sendable {
    var currentVersion: String { get }
    func checkAndDownload() -> AppUpdateOutcome
    func applyPendingAfterExit(_ restart: AppUpdateRestart) -> String?
}

#if DEBUG
final class StandInUpdates: AppUpdateSource {
    static let variable = "YARDLET_UPDATE_QA"
    private let version: String

    init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard QABackground.isOn, let version = environment[Self.variable], !version.isEmpty else { return nil }
        self.version = version
    }

    let currentVersion = "0.0.1"
    func checkAndDownload() -> AppUpdateOutcome { .downloaded(version) }
    func applyPendingAfterExit(_ restart: AppUpdateRestart) -> String? { "\(version), stand-in, restart \(restart)" }
}
#endif
