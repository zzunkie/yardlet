import Foundation
import Observation

@MainActor
@Observable
final class YardletStagedUpdate {
    static let checkInterval: Duration = .seconds(60)

    private(set) var ready: YardletUpdater.Candidate?

    @ObservationIgnored private let root: URL
    @ObservationIgnored private let bundleIdentifier: String?
    @ObservationIgnored private let installedBundle: URL
    @ObservationIgnored private let digests = YardletUpdater.ExecutableDigests()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var isChecking = false

    init(root: URL = YardletUpdater.rootURL, bundleIdentifier: String? = Bundle.main.bundleIdentifier,
         installedBundle: URL = Bundle.main.bundleURL) {
        self.root = root
        self.bundleIdentifier = bundleIdentifier
        self.installedBundle = installedBundle
    }

    func start(interval: Duration = checkInterval) {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: interval)
            }
        }
    }

    func checkNow() {
        guard task != nil else { return }
        Task { await check() }
    }

    func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let (root, identifier, installed, digests) = (root, bundleIdentifier, installedBundle, digests)
        let found = await Task.detached(priority: .utility) {
            try? YardletUpdater.pending(root: root, bundleIdentifier: identifier, installedBundle: installed,
                                        digests: digests)
        }.value
        if found != ready { ready = found }
    }
}

extension MenuBarMenu.UpdateLine {
    init?(ready: YardletUpdater.Candidate?, sparkleVersion: String? = nil, isWaiting: Bool) {
        if isWaiting {
            self = .waiting
        } else if let ready {
            self = .ready(build: ready.build)
        } else if let sparkleVersion {
            self = .ready(build: sparkleVersion)
        } else {
            return nil
        }
    }
}
