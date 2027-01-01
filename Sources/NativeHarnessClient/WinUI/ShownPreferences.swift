import Foundation
import Observation

@MainActor
@Observable
final class ShownPreferences {
    static let shared = ShownPreferences(defaults: .yardlet)

    private(set) var suggestsPages: Bool
    private(set) var autoFixPrompt: PullRequestAutoFixPrompt
    private(set) var showsTaskServers: Bool
    private(set) var usesClaudeAIConnectors: Bool
    private(set) var homeView: NewTaskHomeView
    private(set) var homeShowsRunning: Bool
    private(set) var hidesConnectorOffers: Bool
    private(set) var openedSetupSteps: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored nonisolated(unsafe) private var changes: (any NSObjectProtocol)?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        suggestsPages = BrowserPageSuggestionPreference.isOn(in: defaults)
        autoFixPrompt = .current(in: defaults)
        showsTaskServers = TaskServersPreference.isOn(in: defaults)
        usesClaudeAIConnectors = ClaudeAIConnectorPreference.isEnabled(in: defaults)
        homeView = Self.homeView(in: defaults)
        homeShowsRunning = defaults.bool(forKey: NewTaskHomeView.runningOpenKey)
        hidesConnectorOffers = defaults.bool(forKey: ConnectorImportSuggestion.dismissedKey)
        openedSetupSteps = defaults.string(forKey: ConnectorSetupProgress.key) ?? ""
        changes = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.read() }
        }
    }

    deinit {
        if let changes { NotificationCenter.default.removeObserver(changes) }
    }

    func read() {
        take(BrowserPageSuggestionPreference.isOn(in: defaults), as: \.suggestsPages)
        take(PullRequestAutoFixPrompt.current(in: defaults), as: \.autoFixPrompt)
        take(TaskServersPreference.isOn(in: defaults), as: \.showsTaskServers)
        take(ClaudeAIConnectorPreference.isEnabled(in: defaults), as: \.usesClaudeAIConnectors)
        take(Self.homeView(in: defaults), as: \.homeView)
        take(defaults.bool(forKey: NewTaskHomeView.runningOpenKey), as: \.homeShowsRunning)
        take(defaults.bool(forKey: ConnectorImportSuggestion.dismissedKey), as: \.hidesConnectorOffers)
        take(defaults.string(forKey: ConnectorSetupProgress.key) ?? "", as: \.openedSetupSteps)
    }

    func set(_ value: Any, for key: String) {
        defaults.set(value, forKey: key)
        read()
    }

    private static func homeView(in defaults: UserDefaults) -> NewTaskHomeView {
        defaults.string(forKey: NewTaskHomeView.key).flatMap(NewTaskHomeView.init) ?? .now
    }

    private func take<Value: Equatable>(_ value: Value, as path: ReferenceWritableKeyPath<ShownPreferences, Value>) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    func follow(_ look: @escaping @MainActor (ShownPreferences) -> Void, _ changed: @escaping @MainActor () -> Bool) {
        withObservationTracking { look(self) } onChange: { [weak self] in
            Task { @MainActor in
                guard changed() else { return }
                self?.follow(look, changed)
            }
        }
    }
}
