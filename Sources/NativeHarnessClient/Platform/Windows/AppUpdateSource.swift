import Foundation
import Synchronization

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
    static let nothingPublished = "no Windows release"

    private static func plain(_ reason: String) -> String {
        reason.replacing(/Os \{ code: (-?\d+)[^}]*\}/) { "(os error \($0.1))" }
            .replacing(/StatusCode\((\d{3})\)/) { "http status: \($0.1)" }
            .replacing(/InvalidCertificate\(|InvalidMessage\(|AlertReceived\(/, with: "tls: ")
            .replacing(/HostNotFound/, with: "no such host")
            .replacing(/ConnectionFailed/, with: "connection refused")
            .replacing(/kind: UnexpectedEof/, with: "connection reset")
            .replacing(/Timeout\(/, with: "timed out (")
    }

    static func words(for told: String) -> String {
        let reason = plain(told), text = reason.lowercased()
        if reason == missingInformation || text.contains("expected value") || text.contains("eof while parsing") {
            return L10n.string("The server's answer couldn't be read.")
        }
        if reason == nothingPublished { return L10n.string("No Windows version was found.") }
        if text.contains("checksum did not match") { return L10n.string("The download was damaged. Yardlet tries again later.") }
        if let words = ConnectionWords.of(reason) { return words }
        if let status = text.firstMatch(of: /http status: (\d{3})/).flatMap({ Int($0.1) }) { return ConnectionWords.status(status) }
        let code = text.firstMatch(of: /\(os error (\d+)\)/).flatMap { UInt32($0.1) }
        return code.map { WindowsErrorWords.sentence($0) }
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
    var forRetry: Duration = .seconds(15 * 60)
    var forNext: Duration = .seconds(4 * 60 * 60)
    static let retries = 4

    func pause(afterFailures failures: Int) -> Duration {
        (1...Self.retries).contains(failures) ? forRetry : forNext
    }
}

enum AppUpdateRestart: Equatable, Sendable {
    case none
    case whileWatched
    case unattended
}

enum AppUpdateHandOver: Equatable, Sendable {
    case nothing
    case left(String)
    case failed(String)
    case handedOver(String)

    static func of<Asset>(waiting: () -> Asset?, version: (Asset) -> String, over current: String, confirmed: String?,
                          apply: (Asset) -> Bool) -> Self {
        guard let asset = waiting() else { return .nothing }
        let next = version(asset)
        guard AppUpdateVersion.mayInstall(next, over: current, confirmed: confirmed) else { return .left(next) }
        return apply(asset) ? .handedOver(next) : .failed(next)
    }
}

protocol AppUpdateSource: AnyObject, Sendable {
    var currentVersion: String { get }
    var pendingVersion: String? { get }
    func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome
    func applyPendingAfterExit(_ restart: AppUpdateRestart, confirmedVersion: String?) -> AppUpdateHandOver
}

#if DEBUG
final class StandInUpdates: AppUpdateSource {
    static let variable = "YARDLET_UPDATE_QA"
    static let secondsVariable = "YARDLET_UPDATE_QA_SECONDS"
    private let version: String
    private let seconds: Double
    private let isDownloaded = Mutex(false)

    init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard QABackground.isOn, let version = environment[Self.variable], !version.isEmpty else { return nil }
        self.version = version
        seconds = environment[Self.secondsVariable].flatMap(Double.init) ?? 0
    }

    let currentVersion = "0.0.1"
    var pendingVersion: String? { isDownloaded.withLock { $0 } ? version : nil }
    func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome {
        defer { isDownloaded.withLock { $0 = true } }
        guard seconds > 0 else { return .downloaded(version) }
        for percent in 0..<100 {
            telling(AppUpdateDownload(version: version, percent: percent))
            Thread.sleep(forTimeInterval: seconds / 100)
        }
        return .downloaded(version)
    }
    func applyPendingAfterExit(_ restart: AppUpdateRestart, confirmedVersion: String?) -> AppUpdateHandOver {
        let handOver = AppUpdateHandOver.of(waiting: { pendingVersion }, version: { $0 }, over: currentVersion,
                                            confirmed: confirmedVersion, apply: { _ in true })
        guard case let .handedOver(version) = handOver else { return handOver }
        return .handedOver("\(version), stand-in, restart \(restart)")
    }
}
#endif
