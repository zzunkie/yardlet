import AppKit
import Observation
import Sparkle

@MainActor
@Observable
final class YardletSparkle: NSObject, SPUUpdaterDelegate {
    nonisolated static func isConfigured(_ info: [String: Any]?) -> Bool {
        ["SUFeedURL", "SUPublicEDKey"].allSatisfy { key in
            (info?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
    }

    private(set) var canCheckForUpdates = false
    var checksAutomatically = false {
        didSet {
            guard let updater = controller?.updater, updater.automaticallyChecksForUpdates != checksAutomatically
            else { return }
            updater.automaticallyChecksForUpdates = checksAutomatically
        }
    }

    @ObservationIgnored var willRelaunch: () -> Void = {}
    @ObservationIgnored var updateCycleEnded: () -> Void = {}

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init?(info: [String: Any]? = Bundle.main.infoDictionary) {
        guard Self.isConfigured(info) else { return nil }
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self,
                                                  userDriverDelegate: nil)
    }

    func start() {
        guard let controller, observations.isEmpty else { return }
        controller.startUpdater()
        let updater = controller.updater
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
                MainActor.assumeIsolated { self?.canCheckForUpdates = change.newValue ?? false }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] _, change in
                MainActor.assumeIsolated { self?.checksAutomatically = change.newValue ?? false }
            },
        ]
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        willRelaunch()
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        updateCycleEnded()
    }
}
