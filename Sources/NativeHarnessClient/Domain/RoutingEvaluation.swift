import Foundation
import Observation

struct RoutingLedgerEntry: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case turn
        case agentRun
    }

    enum Origin: String, Codable, Sendable {
        case person
        case schedule
        case childTask
        case agentRun
    }

    enum Outcome: String, Codable, Sendable {
        case completed
        case failed
        case stopped
        case usageLimit
    }

    struct Tokens: Codable, Equatable, Sendable {
        var input: Int64?
        var cachedInput: Int64?
        var output: Int64?
    }

    struct Changes: Codable, Equatable, Sendable {
        var files: Int
        var additions: Int
        var deletions: Int
    }

    var version = 1
    var kind: Kind
    var taskID: UUID
    var runID: UUID?
    var parentTaskID: UUID?
    var origin: Origin
    var harness: String
    var model: String?
    var effort: String?
    var account: String?
    var projectID: UUID?
    var workspacePath: String
    var startedAt: Date?
    var endedAt: Date
    var outcome: Outcome
    var tokens: Tokens?
    var head: String?
    var changes: Changes?
}

@MainActor
@Observable
final class RoutingEvaluationStore {
    static let enabledKey = "Yardlet.routingEvaluation.enabled"

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled {
                timesTurnedOff += 1
                state = RoutingEvaluationState()
                let writer = writer
                Task { await writer.removeAll() }
            }
        }
    }

    @ObservationIgnored private(set) var timesTurnedOff = 0
    @ObservationIgnored let directory: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let writer: RoutingLedgerWriter

    private(set) var state: RoutingEvaluationState

    var ledgerURL: URL { directory.appending(path: "ledger.jsonl") }
    var stateURL: URL { directory.appending(path: "state.json") }
    var reportsDirectory: URL { directory.appending(path: "reports", directoryHint: .isDirectory) }
    var judgeFolder: URL { directory.appending(path: "judges", directoryHint: .isDirectory) }

    var lastReportURL: URL? { state.lastReport.map { reportsDirectory.appending(path: $0) } }

    var routingBlock: String? {
        isEnabled ? RoutingEvaluationAggregation.routingBlock(state.routing) : nil
    }

    init(directory: URL, defaults: UserDefaults = .yardlet) {
        self.directory = directory
        self.defaults = defaults
        writer = RoutingLedgerWriter(url: directory.appending(path: "ledger.jsonl"))
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        state = (try? Data(contentsOf: directory.appending(path: "state.json")))
            .flatMap { try? RoutingLedgerWriter.decoder.decode(RoutingEvaluationState.self, from: $0) }
            ?? RoutingEvaluationState()
    }

    static func live() -> RoutingEvaluationStore {
        RoutingEvaluationStore(directory: FileManager.default.homeDirectoryForCurrentUser
            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
            .appending(path: "evaluation", directoryHint: .isDirectory))
    }

    func record(_ entry: RoutingLedgerEntry) async {
        guard isEnabled else { return }
        await writer.append(entry)
    }

    func entries() async -> [RoutingLedgerEntry] {
        await writer.entries()
    }

    func finish(_ result: RoutingEvaluationResult, evaluatedThrough: Date?, at now: Date) async {
        guard isEnabled else { return }
        let name = "\(Self.reportName.string(from: now)).md"
        let next = RoutingEvaluationState(lastRunAt: now, lastReport: name,
                                          evaluatedThrough: evaluatedThrough ?? state.evaluatedThrough,
                                          routing: result.routing)
        state = next
        await writer.write(report: result.report, named: name, state: next)
    }

    private static let reportName: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        return formatter
    }()
}

actor RoutingLedgerWriter {
    let url: URL

    init(url: URL) { self.url = url }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    func append(_ entry: RoutingLedgerEntry) {
        guard var line = try? Self.encoder.encode(entry) else { return }
        line.append(0x0A)
        let manager = FileManager.default
        if !manager.fileExists(atPath: url.path(percentEncoded: false)) {
            try? StateFile.write(Data(), to: url, isPrivate: true)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }

    func write(report: String, named name: String, state: RoutingEvaluationState) {
        let folder = url.deletingLastPathComponent()
        let reports = folder.appending(path: "reports", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        Self.writePrivately(Data(report.utf8), to: reports.appending(path: name))
        if let data = try? Self.encoder.encode(state) {
            Self.writePrivately(data, to: folder.appending(path: "state.json"))
        }
    }

    private static func writePrivately(_ data: Data, to url: URL) {
        try? StateFile.write(data, to: url, isPrivate: true)
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    func entries() -> [RoutingLedgerEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? Self.decoder.decode(RoutingLedgerEntry.self, from: Data($0)) }
    }
}

enum RoutingModelReading {
    static let effortSelectorIDs: Set<String> = ["effort", "effortLevel", "reasoningEffort", "thinking", "thinkingLevel"]

    static func model(in selectors: [ProviderCapabilitySelector]) -> String? {
        value(selectors.first { $0.id == "model" || $0.category == "model" })
    }

    static func effort(in selectors: [ProviderCapabilitySelector]) -> String? {
        value(selectors.first { effortSelectorIDs.contains($0.id) || $0.category == "thought_level" })
    }

    private static func value(_ selector: ProviderCapabilitySelector?) -> String? {
        guard let value = selector?.currentValue.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        return value
    }
}
