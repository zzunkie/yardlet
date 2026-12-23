import Foundation

@MainActor
final class AppBrowser {
    static let shared = AppBrowser()
    nonisolated static var isAvailable: Bool { WebPageHost.installedRuntime != nil }

    let root: URL
    private(set) lazy var profiles = BrowserTaskProfiles(root: root)
    private(set) lazy var addressHistory = BrowserAddressHistory(file: root.appending(path: "AddressHistory.json"))
    private(set) lazy var choices = WebPageSiteChoices(file: root.appending(path: "SiteChoices.json"))
    private(set) weak var host: WebPageHost?
    let searchSuggest = BrowserSearchSuggestService()
    private var started: BrowserHostClient?
    private var preferences: (any NSObjectProtocol)?

    private init() {
        let data = (try? WindowsDataFolder.url()) ?? FileManager.default.temporaryDirectory
        root = data.appending(path: "Browser", directoryHint: .isDirectory)
    }

    var client: BrowserHostClient {
        if let started { return started }
        let client = BrowserHostClient { [unowned self] in
            let host = try WebPageHost(folder: self.root, choices: self.choices, downloads: QABrowserCheck.folder)
            self.host = host
            return host
        }
        client.profileForSession = { [unowned self] in self.profiles.profile(for: $0) }
        client.openingProfileForSession = { [unowned self] in self.profiles.opening(for: $0) }
        client.profileSummary = { [unowned self] in self.profiles.summary(for: $0) }
        client.onSessionClosed = { [unowned self] in self.profiles.forgetChoice(of: $0) }
        client.externalApps = WindowsExternalApps()
        client.addressHistory = addressHistory
        client.mutesAgentTabs = BrowserAgentMutePreference.isOn()
        preferences = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { [weak client] _ in
            Task { @MainActor in client?.mutesAgentTabs = BrowserAgentMutePreference.isOn() }
        }
        started = client
        return client
    }

    func shutDown() {
        guard let started else { return }
        started.terminateHost()
        addressHistory.saveBeforeQuitting()
    }
}
