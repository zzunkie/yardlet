import Foundation

@MainActor
final class AppBrowser {
    static let shared = AppBrowser()
    nonisolated static var isAvailable: Bool { WebPageHost.installedRuntime != nil }

    let root: URL
    private(set) lazy var profiles = BrowserTaskProfiles(root: root, profileFolders: WebPageRules.profileFolders)
    private(set) lazy var addressHistory = BrowserAddressHistory(file: root.appending(path: "AddressHistory.json"))
    private(set) lazy var choices = WebPageSiteChoices(file: root.appending(path: "SiteChoices.json"))
    private(set) weak var host: WebPageHost?
    weak var notifications: (any SystemNotificationCenter)?
    var openSettings: (@MainActor (SettingsDestination) -> Void)?
    let searchSuggest = WindowsHTTPTransport.live().map { transport in
        BrowserSearchSuggestService(ask: { try await transport.send($0) })
    } ?? BrowserSearchSuggestService()
    private var started: BrowserHostClient?
    private var preferences: (any NSObjectProtocol)?
    private var tidying: Task<Void, Never>?
    private var leaving: Set<String> = []
    private var leavingChecks: Task<Void, Never>?
    private var toldDownload: String?
    private static let tidyInterval: Duration = .seconds(6 * 3600)
    private static let leavingDelays: [Duration] = [.seconds(1), .seconds(10), .seconds(60), .seconds(300), .seconds(1800)]

    private init() {
        let data = (try? WindowsDataFolder.url()) ?? FileManager.default.temporaryDirectory
        root = data.appending(path: "Browser", directoryHint: .isDirectory)
    }

    var client: BrowserHostClient {
        if let started { return started }
        tidy(atStart: true)
        let client = BrowserHostClient { [unowned self] in
            let host = try WebPageHost(folder: self.root, choices: self.choices, downloads: QABrowserCheck.folder)
            host.isLayoutHeld = { [unowned self] in self.started?.holdsLayout($0) == true }
            self.host = host
            WindowsAgentToolService.shared.browserStarted()
            return host
        }
        client.onAgentActivity = { BrowserAgentUse.shared.noteUse(session: $0, tab: $1) }
        client.onTabClosed = { BrowserAgentUse.shared.tabClosed($0) }
        client.profileForSession = { [unowned self] in self.profiles.profile(for: $0) }
        client.openingProfileForSession = { [unowned self] in self.profiles.opening(for: $0) }
        client.profileSummary = { [unowned self] in self.profiles.summary(for: $0) }
        client.onSessionClosed = { [unowned self] in self.profiles.forgetChoice(of: $0) }
        client.onHostEnded = { [unowned self] in
            self.tidy(atStart: false)
            self.removeOnceLetGo([])
        }
        client.externalApps = WindowsExternalApps()
        client.addressHistory = addressHistory
        client.carriesFilledValue = { WindowsAgentToolService.shared.broker.carriesVaultValue($0) }
        client.isMemoryCritical = { MacConditionReader.memoryPressure() == .critical }
        Self.follow(client)
        preferences = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { [weak client] _ in
            Task { @MainActor in client.map(Self.follow) }
        }
        started = client
        keepTidying()
        return client
    }

    private static func follow(_ client: BrowserHostClient) {
        client.mutesAgentTabs = BrowserAgentMutePreference.isOn()
        client.memorySaverLevel = MemorySaverPreference.level()
        client.isMemorySaverOn = MemorySaverPreference.isOn()
    }

    func agentTab(of session: UUID) -> BrowserTab? {
        guard let used = BrowserAgentUse.shared.tabs[session] else { return nil }
        return client.tabs(forSession: session).first { $0.id == used }
    }

    func chooseProfile(_ choice: BrowserTaskProfiles.Choice, for session: UUID) {
        guard profiles.choose(choice, for: session) else { return }
        client.reopenTabs(forSession: session, cause: .profileChanged)
    }

    func removeNamedProfile(_ id: BrowserTaskProfiles.NamedProfile.ID) {
        let name = BrowserTaskProfiles.namedFolderPrefix + id.uuidString
        host?.deleteProfile(name)
        for session in profiles.removeNamedProfile(id) { client.reopenTabs(forSession: session, cause: .profileChanged) }
        host?.forgetZoom(of: name)
        choices.forget(profile: name)
        removeOnceLetGo([name])
    }

    private func removeOnceLetGo(_ profiles: Set<String>) {
        leaving.formUnion(profiles)
        guard !leaving.isEmpty else { return }
        leavingChecks?.cancel()
        let folder = WebPageRules.dataFolder(in: root)
        leavingChecks = Task { [weak self] in
            var tries = 0
            while let names = self?.leaving {
                let left = await Task.detached(priority: .utility) { WebPageRules.removeFolders(of: names, in: folder) }.value
                guard !Task.isCancelled else { return }
                if tries > 0 {
                    self?.leaving = left
                    if left.isEmpty { return QAEventLog.shared.write("browser: no folder of a deleted profile is left") }
                }
                let delay = Self.leavingDelays[min(tries, Self.leavingDelays.count - 1)]
                do { try await Task.sleep(for: delay) } catch { return }
                tries += 1
            }
        }
    }

    private func keepTidying() {
        guard tidying == nil else { return }
        tidying = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: Self.tidyInterval) } catch { return }
                guard let self else { return }
                self.tidy(atStart: false)
            }
        }
    }

    private var openProfiles: Set<String>? {
        guard let started, started.isHostRunning else { return nil }
        return Set(started.sessionsWithTabs.map { WebPageRules.profileName(of: profiles.profile(for: $0)) })
    }

    private func tidy(atStart: Bool) {
        let kept = Set(profiles.namedProfiles.map { BrowserTaskProfiles.namedFolderPrefix + $0.id.uuidString })
        let removes = atStart && !profiles.cannotReadList
        let folder = WebPageRules.dataFolder(in: root), open = openProfiles
        Task.detached(priority: .utility) { [weak self] in
            let names = BrowserTaskProfiles.contents(of: folder)
            let left = Set(WebPageRules.leftProfileFolders(names, keeping: kept))
            if removes {
                for name in left { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
                let stuck = WebPageRules.namedProfiles(of: left.intersection(BrowserTaskProfiles.contents(of: folder)))
                await self?.removeOnceLetGo(stuck)
            }
            let uses = BrowserTaskProfiles.cacheUse(in: folder, folders: WebPageRules.cacheFolders(names, openProfiles: open)
                .filter { !left.contains($0) })
            BrowserTaskProfiles.pruneCaches(of: BrowserTaskProfiles.cachesToPrune(uses, now: Date()), in: folder)
        }
    }

    func downloadFinished(_ download: BrowserDownload) {
        let identifier = "yardlet-download-\(download.id)-\(download.path.hashValue)"
        guard let notifications, identifier != toldDownload else { return }
        toldDownload = identifier
        Task {
            guard await notifications.authorization().isDeliverable else { return }
            await notifications.post(title: L10n.string("Download finished"), body: download.fileName, identifier: identifier)
        }
    }

    func saveAddresses() {
        if started != nil { addressHistory.saveBeforeQuitting() }
    }

    func shutDown() {
        started?.terminateHost()
        saveAddresses()
    }
}
