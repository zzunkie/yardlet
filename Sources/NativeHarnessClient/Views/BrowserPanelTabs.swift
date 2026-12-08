import AppKit
import SwiftUI

enum BrowserTabTitle {
    static func make(pageTitle: String, address: String?) -> String {
        let trimmed = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != "about:blank" { return trimmed }
        if let address, address != "about:blank", !address.isEmpty {
            return URL(string: address)?.host() ?? address
        }
        return L10n.string("New tab")
    }
}

@MainActor
enum BrowserFaviconImage {
    private static let cache = NSCache<NSData, NSImage>()

    static func image(_ png: Data) -> NSImage? {
        if let image = cache.object(forKey: png as NSData) { return image }
        guard let image = NSImage(data: png) else { return nil }
        image.size = NSSize(width: 16, height: 16)
        cache.setObject(image, forKey: png as NSData)
        return image
    }
}

struct BrowserTabMenuActions: Sendable {
    var address: @MainActor @Sendable (UUID) -> String?
    var isOpen: @MainActor @Sendable (UUID) -> Bool
    var newTabToTheRight: @MainActor @Sendable (UUID) -> Void
    var reload: @MainActor @Sendable (UUID) -> Void
    var duplicate: @MainActor @Sendable (UUID) -> Void
    var setMuted: @MainActor @Sendable (UUID, Bool) -> Void = { _, _ in }
    var canMute: @MainActor @Sendable (UUID) -> Bool = { _ in false }

    @MainActor
    static func make(for workspace: TaskWorkspaceState) -> Self {
        BrowserTabMenuActions(
            address: { [weak workspace] key in workspace?.browserTabAddress(key) },
            isOpen: { [weak workspace] key in
                guard let workspace else { return false }
                return workspace.browserClient == nil || workspace.isBrowserTabOpen(key)
            },
            newTabToTheRight: { [weak workspace] key in
                if workspace?.openBrowserTab(after: TaskSurfaceNavigationProjection.browserTabID(key)) == nil { NSSound.beep() }
            },
            reload: { [weak workspace] key in
                guard let workspace else { return }
                if workspace.browserClient == nil { workspace.browserTabs.preview(for: key).reload() }
                else { workspace.reloadBrowserTab(key) }
            },
            duplicate: { [weak workspace] key in
                if workspace?.duplicateBrowserTab(key) == nil { NSSound.beep() }
            },
            setMuted: { [weak workspace] key, muted in workspace?.setBrowserTabMuted(key, muted) },
            canMute: { [weak workspace] key in workspace?.isBrowserTabOpen(key) ?? false })
    }

    static func copiableAddress(_ address: String?) -> String? {
        guard let address, !address.isEmpty, !address.hasPrefix("about:blank"), URL(string: address) != nil else { return nil }
        return address
    }

    static func externalURL(_ address: String?) -> URL? {
        guard let address, let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return nil
        }
        return url
    }
}

struct WorkSurfaceTabMenu: View {
    let tabID: String
    let navigation: WorkSurfaceNavigation

    private typealias Navigation = TaskSurfaceNavigationProjection

    var body: some View {
        if let key = Navigation.browserKey(inTab: tabID), let browser = navigation.browserMenu {
            let address = browser.address(key)
            Button(L10n.string("New Tab to the Right")) { browser.newTabToTheRight(key) }
            Button(L10n.string("Reload")) { browser.reload(key) }
                .disabled(!browser.isOpen(key))
            Button(L10n.string("Duplicate")) { browser.duplicate(key) }
            if browser.canMute(key) {
                let muted = navigation.tabs.first(where: { $0.id == tabID })?.audio == .muted
                Button(muted ? L10n.string("Unmute Tab") : L10n.string("Mute Tab")) { browser.setMuted(key, !muted) }
            }
            if let copied = BrowserTabMenuActions.copiableAddress(address) {
                Button(L10n.string("Copy URL")) { TranscriptClipboard.copy(copied) }
            }
            if let url = BrowserTabMenuActions.externalURL(address) {
                Button(L10n.string("Open in External Browser")) { OutsideBrowser.open(url) }
            }
            Divider()
        }
        if let terminal = navigation.terminalMenu {
            Button(L10n.string("Rename…")) { terminal.rename(tabID) }
            Button(L10n.string("Restart")) { terminal.restart(tabID) }
            Divider()
        }
        let ids = navigation.tabs.map(\.id)
        let index = ids.firstIndex(of: tabID)
        let closable = Set(navigation.tabs.filter(\.isClosable).map(\.id))
        let others = ids.filter { $0 != tabID && closable.contains($0) }
        let right = index.map { Array(ids[($0 + 1)...]).filter { closable.contains($0) } } ?? []
        Button(L10n.string("Close Tab")) { navigation.closeTab(tabID) }
            .disabled(navigation.tabs.first(where: { $0.id == tabID })?.isClosable == false)
        Button(L10n.string("Close Other Tabs")) { navigation.closeTabs(others) }
            .disabled(others.isEmpty)
        Button(L10n.string("Close Tabs to the Right")) { navigation.closeTabs(right) }
            .disabled(right.isEmpty)
    }
}
