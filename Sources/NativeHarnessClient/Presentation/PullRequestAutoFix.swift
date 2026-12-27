import Foundation
import Observation

enum PullRequestAutoFixPrompt: String, CaseIterable, Sendable {
    case ask
    case never

    static let preferenceKey = "YardletPullRequestAutoFixPrompt"

    static func current(in defaults: UserDefaults = .yardlet) -> PullRequestAutoFixPrompt {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .ask
    }

    var title: String {
        switch self {
        case .ask: L10n.string("autoFix.prompt.ask")
        case .never: L10n.string("autoFix.prompt.never")
        }
    }
}

struct PullRequestAutoFixRecord: Codable, Equatable, Sendable {
    enum Choice: String, Codable, Sendable {
        case on
        case off
    }

    var choice: Choice?
    var pullRequestURL: URL?
    var folderPath: String?
    var taskID: UUID?
    var isListed: Bool?
    var sentEvents: [String] = []
    var lastSentAt: Date?

    static let sentEventLimit = 20

    var isOn: Bool { choice == .on }

    var isActive: Bool { isOn && (taskID == nil || isListed == true) }

    mutating func recordSent(_ key: String, at date: Date) {
        sentEvents.removeAll { $0 == key }
        sentEvents.append(key)
        if sentEvents.count > Self.sentEventLimit { sentEvents.removeFirst(sentEvents.count - Self.sentEventLimit) }
        lastSentAt = date
    }
}

enum AutomaticDelivery: Equatable {
    case taken
    case refused(String?)
    case failed(String?)
}

struct PullRequestAutoFixRetries {
    private var failed: Set<String> = []

    mutating func isDone(with message: String, for taskID: UUID, after delivery: AutomaticDelivery) -> Bool {
        let key = "\(taskID)|\(message)"
        switch delivery {
        case .taken:
            failed.remove(key)
            return true
        case .refused:
            return false
        case .failed:
            guard failed.remove(key) == nil else { return true }
            failed.insert(key)
            return false
        }
    }
}

enum PullRequestAutoFixDecision: Equatable, Sendable {
    case none
    case wait(eventKey: String)
    case send(eventKey: String, message: String)
}

enum PullRequestAutoFixPolicy {
    static func asks(record: PullRequestAutoFixRecord?, prompt: PullRequestAutoFixPrompt,
                     detail: PullRequestDetail?) -> Bool {
        prompt == .ask && record?.choice == nil && detail?.isOpen == true
    }

    static func eventKey(_ detail: PullRequestDetail) -> String? {
        let failed = detail.failedChecks
        guard detail.isOpen, !failed.isEmpty, detail.count(.pending) == 0 else { return nil }
        let names = failed.map { [$0.workflow, $0.name].compactMap { $0 }.joined(separator: "/") }.sorted()
        return ([detail.headSHA ?? "?"] + names).joined(separator: "|")
    }

    static func decide(record: PullRequestAutoFixRecord?, detail: PullRequestDetail?,
                       taskIsIdle: Bool) -> PullRequestAutoFixDecision {
        guard let record, record.isActive, let detail, let key = eventKey(detail),
              !record.sentEvents.contains(key) else { return .none }
        guard taskIsIdle else { return .wait(eventKey: key) }
        return .send(eventKey: key, message: message(for: detail))
    }

    static func message(for detail: PullRequestDetail) -> String {
        let branch = detail.headBranch ?? "this branch"
        let checks = detail.failedChecks.map(\.name).joined(separator: ", ")
        var lines = ["Fix the failing CI checks on \(branch) (pull request #\(detail.number)): \(checks)."]
        let runs = Array(Set(detail.failedChecks.compactMap(\.runID))).sorted()
        if !runs.isEmpty {
            lines.append("Read the failed logs with " + runs.map { "`gh run view \($0) --log-failed`" }
                .joined(separator: ", ") + ", fix the cause, and push the fix to this branch.")
        } else {
            lines.append("Read the failed checks' logs, fix the cause, and push the fix to this branch.")
        }
        return lines.joined(separator: "\n")
    }

    static func draft(for detail: PullRequestDetail, logs: [String: String]) -> String {
        var text = message(for: detail)
        for check in detail.failedChecks {
            guard let log = logs[check.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !log.isEmpty else {
                continue
            }
            let excerpt = GitHubPullRequestDetailClient.tail(log, lines: 40, bytes: 6 * 1024)
            text += "\n\n\(check.name):\n```\n\(excerpt)\n```"
        }
        return text
    }
}

@MainActor
@Observable
final class PullRequestAutoFixStore {
    static let defaultsKey = "Yardlet.pullRequestAutoFix.tasks"

    private(set) var records: [UUID: PullRequestAutoFixRecord]
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .yardlet) {
        self.defaults = defaults
        let stored = defaults?.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([String: PullRequestAutoFixRecord].self, from: $0) } ?? [:]
        records = Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in
            UUID(uuidString: key).map { ($0, value) }
        })
    }

    func record(for taskID: UUID) -> PullRequestAutoFixRecord? { records[taskID] }

    func setChoice(_ choice: PullRequestAutoFixRecord.Choice, for taskID: UUID, pullRequestURL: URL?,
                   folder: URL?, owner: UUID? = nil) {
        var record = records[taskID] ?? PullRequestAutoFixRecord()
        record.choice = choice
        if let owner { record.taskID = owner }
        if let pullRequestURL { record.pullRequestURL = pullRequestURL }
        if let folder { record.folderPath = folder.path(percentEncoded: false) }
        save(record, for: taskID)
    }

    func follow(_ pullRequestURL: URL, folder: URL, for taskID: UUID) {
        guard var record = records[taskID], record.isOn,
              record.pullRequestURL != pullRequestURL || record.folderPath != folder.path(percentEncoded: false)
        else { return }
        record.pullRequestURL = pullRequestURL
        record.folderPath = folder.path(percentEncoded: false)
        save(record, for: taskID)
    }

    func recordSent(_ key: String, at date: Date, for taskID: UUID) {
        var record = records[taskID] ?? PullRequestAutoFixRecord()
        record.recordSent(key, at: date)
        save(record, for: taskID)
    }

    func move(_ source: UUID, to target: UUID, owner: UUID?) {
        guard var record = records.removeValue(forKey: source) else { return }
        record.taskID = owner
        record.isListed = nil
        records[target] = record
        write()
    }

    func setListed(_ listed: Set<UUID>, of owner: UUID) {
        for (key, record) in records where record.taskID == owner && record.isListed != listed.contains(key) {
            var record = record
            record.isListed = listed.contains(key)
            save(record, for: key)
        }
    }

    func forget(_ taskID: UUID) {
        let left = records.filter { $0.key != taskID && $0.value.taskID != taskID }
        guard left.count != records.count else { return }
        records = left
        write()
    }

    var enabledTaskIDs: [UUID] { records.filter { $0.value.isActive }.map(\.key) }

    private func save(_ record: PullRequestAutoFixRecord, for taskID: UUID) {
        guard records[taskID] != record else { return }
        records[taskID] = record
        write()
    }

    private func write() {
        guard let defaults else { return }
        if records.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        let stored = Dictionary(uniqueKeysWithValues: records.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
