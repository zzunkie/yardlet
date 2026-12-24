import Foundation

extension BrowserHostPaneController {
    func loginImportMenuItems() -> [BrowserPanelMenuItem] {
        [BrowserPanelMenuItem(L10n.string("Import from Another Browser…")) { [weak self] in self?.startLoginImport() }]
    }

    func startLoginImport() {
        loginImport = client.loginImportRequest(forSession: session, page: tab?.currentURL, suffixes: vault.suffixes)
    }

    func importLogins(from profile: BrowserLoginImport.Profile, sites: [String], history: Bool = false,
                      password: (@Sendable () throws -> Data)? = nil) async throws {
        showVaultNotice(try await client.importFromBrowser(profile, sites: sites, history: history,
                                                           into: client.loginImportProfiles(forSession: session), password: password))
        if let host = tab?.currentURL.flatMap({ URL(string: $0)?.host(percentEncoded: false) }),
           sites.contains(where: { BrowserLoginImport.covers($0, host) }) {
            navigate(.reload)
        }
    }
}

extension BrowserHostClient {
    func importFromBrowser(_ profile: BrowserLoginImport.Profile, sites: [String], history: Bool, into profiles: [BrowserTabProfile?],
                           password: (@Sendable () throws -> Data)? = nil) async throws -> String {
        try await importFromBrowser(profile, sites: sites, history: history, into: profiles, cookies: {
            var secret = profile.browser.keychainService == nil ? Data()
                : try password?() ?? BrowserLoginImport.keychainPassword(for: profile.browser)
            defer { secret.resetBytes(in: 0..<secret.count) }
            return try BrowserLoginImport.cookies(in: profile, sites: sites, password: secret)
        })
    }
}
