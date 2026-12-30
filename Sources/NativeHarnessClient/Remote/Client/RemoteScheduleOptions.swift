import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class RemoteScheduleOptions {
    struct Target: Equatable {
        var place: ScheduleDraft.Place
        var harness: HarnessKind?
        var accountID: String?

        struct Run: Equatable {
            var harness: HarnessKind?
            var accountID: String?
        }

        var run: Run { Run(harness: harness, accountID: accountID) }
    }

    struct Found: Equatable {
        var harness: HarnessKind?
        var startsInNewWorktree: Bool?
    }

    private struct Key: Equatable {
        var target: Target
        var settings: [String: String]
    }

    private(set) var response: RemoteResponse?
    private(set) var problem: String?
    private(set) var hasPicked = false
    private var settings: [String: String] = [:]
    private var read: Key?
    private var consented: Key?
    @ObservationIgnored private var reading: Key?
    @ObservationIgnored private var refused: Key?
    @ObservationIgnored private var opened: Target?
    @ObservationIgnored private var isSeeded = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let existing: ScheduledTask?
    @ObservationIgnored private let ask: @MainActor (RemoteRequest) async -> RemoteResponse
    @ObservationIgnored private let explain: @MainActor (RemoteError?) -> String

    init(existing: ScheduledTask?, ask: @escaping @MainActor (RemoteRequest) async -> RemoteResponse,
         explain: @escaping @MainActor (RemoteError?) -> String) {
        self.existing = existing
        self.ask = ask
        self.explain = explain
    }

    var shownSettings: [RemoteSetting] {
        (response?.settings ?? []).map { setting in
            var setting = setting
            setting.value = settings[setting.id] ?? setting.value
            return setting
        }
    }

    var picks: [String: String] {
        shownSettings.reduce(into: settings) { $0[$1.id] = $1.value }
    }

    func isCurrent(_ target: Target) -> Bool { read == Key(target: target, settings: settings) }

    func forgetSettings() {
        settings = [:]
        problem = nil
    }

    func forget() {
        forgetSettings()
        response = nil
    }

    func readAgain() {
        read = nil
        refused = nil
    }

    func disconnected() {
        generation += 1
        reading = nil
        refused = nil
        if read != nil { read = nil }
        if problem != nil { problem = nil }
    }

    func follow(_ target: Target) async -> Found? {
        var wanted = Key(target: target, settings: settings)
        guard wanted != read, wanted != reading, wanted != refused else { return nil }
        generation += 1
        let current = generation
        opened = opened ?? target
        reading = wanted
        refused = nil
        read = nil
        problem = nil
        var response = await ask(request(wanted))
        guard current == generation else { return nil }
        var refusal: String?
        while !settings.isEmpty, response.refusesSetting {
            refusal = refusal ?? explain(response.error)
            if let named = response.error?.setting, settings[named] != nil { settings[named] = nil } else { settings = [:] }
            if settings.isEmpty { hasPicked = false }
            wanted.settings = settings
            reading = wanted
            response = await ask(request(wanted))
            guard current == generation else { return nil }
        }
        reading = nil
        guard response.ok else {
            refused = wanted
            problem = explain(response.error)
            return nil
        }
        self.response = response
        var found = Found()
        if !isSeeded {
            isSeeded = true
            if existing == nil { found.startsInNewWorktree = response.worktree ?? false }
            if target == opened { seed(from: response) }
        }
        if response.worktree == nil, case .project = target.place { found.startsInNewWorktree = false }
        found.harness = target.harness ?? response.harness.flatMap(HarnessKind.init(rawValue:))
        var answered = wanted
        answered.target.harness = found.harness
        read = answered
        problem = refusal
        return found
    }

    private func request(_ key: Key) -> RemoteRequest {
        let projectID = if case let .project(id) = key.target.place { id.uuidString } else { RemoteTaskProjection.chatsProjectID }
        return .scheduledTaskOptions(projectID: projectID, harness: key.target.harness?.rawValue, settings: key.settings,
                                     scheduleID: existing?.id.uuidString, accountID: key.target.accountID)
    }

    func choose(_ id: String, _ value: String, for target: Target) {
        let offered = response?.settings ?? [], chosen = offered.first { $0.id == id }
        if chosen?.role == "model" || id == "model" {
            for setting in offered where setting.role == "effort" || setting.role == "speed" { settings[setting.id] = nil }
            settings["fastMode"] = nil
            settings["serviceTier"] = nil
        }
        settings[id] = value
        hasPicked = true
        if chosen?.choices.first(where: { $0.value == value })?.confirm != nil {
            consented = Key(target: target, settings: settings)
        }
    }

    var question: RemoteSetting.Confirmation? {
        shownSettings.lazy.compactMap { setting in
            setting.choices.first { $0.value == setting.value }?.confirm
        }.first
    }

    var hasConsent: Bool { consented != nil && consented == read }

    private func seed(from response: RemoteResponse) {
        guard let saved = existing?.destination, let choice = saved.modelChoice else { return }
        for setting in response.settings ?? [] {
            let offered = setting.choices.map(\.value)
            let value: String? = switch setting.role {
            case "model": choice.model
            case "effort": choice.effort
            case "permission": choice.toolPermission(for: saved.harness)
            case "speed":
                offered == ["off", "on"]
                    ? choice.serviceTier.map { $0 == "default" || $0 == "off" ? "off" : "on" } : choice.serviceTier
            default: nil
            }
            if let value, offered.contains(value) { settings[setting.id] = value }
        }
    }
}

extension RemoteResponse {
    var refusesSetting: Bool {
        guard !ok, let error, error.code == .notAllowed else { return false }
        return error.reason == nil || error.reason == .setting
    }
}
