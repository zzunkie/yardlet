import AppKit
import Foundation
import Observation

enum YardletUpdateWaitPolicy {
    static let quietPeriod: TimeInterval = 5
    static let checkInterval: Duration = .seconds(1)

    enum Step: Equatable {
        case wait(quietSince: Date?)
        case install
    }

    static func step(activeTasks: Int, quietSince: Date?, now: Date,
                     quietPeriod: TimeInterval = quietPeriod) -> Step {
        guard activeTasks == 0 else { return .wait(quietSince: nil) }
        let since = quietSince ?? now
        return now.timeIntervalSince(since) >= quietPeriod ? .install : .wait(quietSince: since)
    }

    static func isStillChosen(_ chosen: YardletUpdater.Candidate, staged: YardletUpdater.Candidate?) -> Bool {
        staged?.executableDigest == chosen.executableDigest
    }
}

enum YardletUpdateOffer: Equatable {
    case waitForTasks
    case installNow
    case cancel

    static func choices(hasRunningTasks: Bool) -> [Self] {
        hasRunningTasks ? [.waitForTasks, .installNow, .cancel] : [.installNow, .cancel]
    }

    var title: String {
        switch self {
        case .waitForTasks: L10n.string("Restart When Tasks Finish")
        case .installNow: L10n.string("Install and Restart")
        case .cancel: L10n.string("Cancel")
        }
    }

    @MainActor
    static func alert(build: String, date: String, hasRunningTasks: Bool, makerIsUnknown: Bool = false) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L10n.string("Install the staged Yardlet build?")
        var message = L10n.format(
            "Build %@, made %@. Yardlet quits, installs it, and opens again. Tasks, drafts and history stay as they are, and the current app is kept for rollback.",
            build, date)
        if makerIsUnknown {
            message += "\n\n" + L10n.string("This Yardlet has no developer's signature, so Yardlet cannot tell who made the staged build. Install it only if you built it.")
        }
        if hasRunningTasks {
            message += "\n\n" + L10n.string("Tasks are still running. Yardlet can wait until they finish, then install and restart on its own.")
        }
        alert.informativeText = message
        for choice in choices(hasRunningTasks: hasRunningTasks) { alert.addButton(withTitle: choice.title) }
        return alert
    }

    @MainActor
    static func sparkleAlert(version: String?, active: [SessionRecord], continuing: Set<UUID>) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = version.map { L10n.format("Install Yardlet %@?", $0) }
            ?? L10n.string("Install the Yardlet update?")
        alert.informativeText = L10n.string("Tasks are still running. Yardlet can wait until they finish, then install and restart on its own.")
            + "\n\n" + QuitConfirmation(active: active, continuing: continuing).message
        for choice in choices(hasRunningTasks: true) { alert.addButton(withTitle: choice.title) }
        return alert
    }

    static func choice(for response: NSApplication.ModalResponse, hasRunningTasks: Bool) -> Self {
        let choices = choices(hasRunningTasks: hasRunningTasks)
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return choices.indices.contains(index) ? choices[index] : .cancel
    }
}

enum YardletUpdateMenu: Hashable {
    case install
    case checkForUpdates
    case waiting
    case cancelWaiting

    static func items(isWaiting: Bool, checksForUpdates: Bool = false) -> [Self] {
        isWaiting ? [.waiting, .cancelWaiting] : [checksForUpdates ? .checkForUpdates : .install]
    }

    var title: String {
        switch self {
        case .install: L10n.string("Install Update…")
        case .checkForUpdates: L10n.string("Check for Updates…")
        case .waiting: L10n.string("Waiting to Update")
        case .cancelWaiting: L10n.string("Cancel Update")
        }
    }

    func isEnabled(canCheckForUpdates: Bool = true) -> Bool {
        switch self {
        case .waiting: false
        case .checkForUpdates: canCheckForUpdates
        case .install, .cancelWaiting: true
        }
    }

    var help: String? {
        self == .waiting ? L10n.string("Yardlet installs the update and restarts once no task is running.") : nil
    }
}

@MainActor
@Observable
final class YardletUpdateWait {
    enum Update: Equatable, Sendable {
        case staged(YardletUpdater.Candidate)
        case sparkle
    }

    enum Outcome: Equatable {
        case quitting
        case keepWaiting
        case stop
    }

    private(set) var update: Update?
    var isWaiting: Bool { update != nil }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var activeTasks: @MainActor () -> Int = { 0 }
    @ObservationIgnored private var install: @MainActor (Update) async -> Outcome = { _ in .stop }
    @ObservationIgnored private var now: @Sendable () -> Date = { Date() }
    @ObservationIgnored private var interval: Duration = YardletUpdateWaitPolicy.checkInterval
    @ObservationIgnored private var quietPeriod: TimeInterval = YardletUpdateWaitPolicy.quietPeriod

    func start(
        _ update: Update,
        activeTasks: @escaping @MainActor () -> Int,
        install: @escaping @MainActor (Update) async -> Outcome,
        now: @escaping @Sendable () -> Date = { Date() },
        interval: Duration = YardletUpdateWaitPolicy.checkInterval,
        quietPeriod: TimeInterval = YardletUpdateWaitPolicy.quietPeriod
    ) {
        task?.cancel()
        self.update = update
        self.activeTasks = activeTasks
        self.install = install
        self.now = now
        self.interval = interval
        self.quietPeriod = quietPeriod
        watch()
    }

    func keepWaiting() {
        guard update != nil, task == nil else { return }
        watch()
    }

    func cancel() {
        task?.cancel()
        task = nil
        update = nil
    }

    private func watch() {
        task = Task { [weak self] in
            var quietSince: Date?
            while !Task.isCancelled {
                guard let self, let update = self.update else { return }
                switch YardletUpdateWaitPolicy.step(activeTasks: self.activeTasks(), quietSince: quietSince,
                                                    now: self.now(), quietPeriod: self.quietPeriod) {
                case let .wait(since):
                    quietSince = since
                case .install:
                    let outcome = await self.install(update)
                    guard !Task.isCancelled, self.update == update else { return }
                    switch outcome {
                    case .quitting:
                        self.task = nil
                        return
                    case .keepWaiting:
                        quietSince = nil
                    case .stop:
                        self.task = nil
                        self.update = nil
                        return
                    }
                }
                let interval = self.interval
                try? await Task.sleep(for: interval)
            }
        }
    }
}
