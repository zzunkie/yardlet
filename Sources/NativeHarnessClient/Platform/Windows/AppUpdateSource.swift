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

    static let missingInformation = "no update information"
    static let noAnswer = "timed out"

    static func words(for reason: String) -> String {
        let text = reason.lowercased()
        if reason == missingInformation || text.contains("expected value at line") || text.contains("eof while parsing") {
            return L10n.string("The server's answer couldn't be read.")
        }
        let code = text.firstMatch(of: /\(os error (\d+)\)/).flatMap { UInt32($0.1) }
        return ConnectionWords.of(reason) ?? code.map { WindowsErrorWords.sentence($0) }
            ?? reason.replacingOccurrences(of: #"https?://[^\s)]+"#, with: "…", options: .regularExpression)
    }
}

struct AppUpdateDownload: Equatable, Sendable {
    let version: String
    let percent: Int

    var words: String { L10n.format("Downloading %@…", version) + " \(min(max(percent, 0), 100))%" }
}

struct AppUpdatePatience: Sendable {
    var forAnswer: Duration = .seconds(2 * 60)
    var forProgress: Duration = .seconds(10 * 60)
}

enum AppUpdateRestart: Equatable, Sendable {
    case none
    case whileWatched
    case unattended
}

protocol AppUpdateSource: AnyObject, Sendable {
    var currentVersion: String { get }
    func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome
    func applyPendingAfterExit(_ restart: AppUpdateRestart) -> String?
}

#if DEBUG
final class StandInUpdates: AppUpdateSource {
    static let variable = "YARDLET_UPDATE_QA"
    static let secondsVariable = "YARDLET_UPDATE_QA_SECONDS"
    private let version: String
    private let seconds: Double

    init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard QABackground.isOn, let version = environment[Self.variable], !version.isEmpty else { return nil }
        self.version = version
        seconds = environment[Self.secondsVariable].flatMap(Double.init) ?? 0
    }

    let currentVersion = "0.0.1"
    func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome {
        guard seconds > 0 else { return .downloaded(version) }
        for percent in 0..<100 {
            telling(AppUpdateDownload(version: version, percent: percent))
            Thread.sleep(forTimeInterval: seconds / 100)
        }
        return .downloaded(version)
    }
    func applyPendingAfterExit(_ restart: AppUpdateRestart) -> String? { "\(version), stand-in, restart \(restart)" }
}
#endif
