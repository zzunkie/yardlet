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
    private(set) var readyVersion: String?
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

    nonisolated static func quitComesFromUpdater(bundleURL: URL = Bundle.main.bundleURL) -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEQuitApplication),
              let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        else { return false }
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = Int(proc_pidpath(pid, &path, UInt32(path.count)))
        guard length > 0 else { return false }
        return isInside(bundleURL, path: String(decoding: path.prefix(length), as: UTF8.self))
    }

    nonisolated static func isInside(_ bundleURL: URL, path: String) -> Bool {
        let bundle = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        let sender = URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return sender.hasPrefix(bundle.hasSuffix("/") ? bundle : bundle + "/")
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        readyVersion = item.displayVersionString
        return false
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        readyVersion = item.displayVersionString
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem,
                 state: SPUUserUpdateState) {
        if choice == .skip || choice == .dismiss && state.stage != .installing { readyVersion = nil }
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        willRelaunch()
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        if error != nil { readyVersion = nil }
        updateCycleEnded()
    }
}
