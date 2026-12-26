import Foundation

@MainActor
struct BrowserPageOffers {
    let client: BrowserHostClient
    let say: @MainActor (String) -> Void
    let importSignIns: @MainActor () -> Void

    func offers(on menu: BrowserContextMenu, of tab: BrowserTab) -> [WebPageMenu.Offer] {
        let own = BrowserPageMenuAction.actions(for: menu, pageURL: tab.currentURL).compactMap { action -> WebPageMenu.Offer? in
            guard let place = Self.place(of: action) else { return nil }
            return WebPageMenu.Offer(place: place, title: action.title) { [weak tab] in
                if let tab { perform(action, on: tab) }
            }
        }
        return own + [WebPageMenu.Offer(place: .last, title: L10n.string("Import from Another Browser…"), choose: importSignIns)]
    }

    nonisolated static func place(of action: BrowserPageMenuAction) -> WebPageMenu.Offer.Place? {
        switch action {
        case .openLinkInNewTab, .openImageInNewTab: .first
        case .searchWeb: .afterEditing
        case .copyLinkAddress, .saveImage, .copyImage: nil
        }
    }

    private func perform(_ action: BrowserPageMenuAction, on tab: BrowserTab) {
        guard action.mayRun(from: tab.currentURL) else { return }
        guard !client.carriesFilledValue(action.value) else {
            return say(L10n.string("The page tried to put the filled password in its address. Yardlet stopped it, so the page did not move."))
        }
        tab.notePersonInput()
        switch action {
        case .openLinkInNewTab(let url), .openImageInNewTab(let url): client.openFromPage(url, in: tab, background: true)
        case .searchWeb(let text):
            if let url = try? BrowserURLPolicy.search(text) { client.openFromPage(url, in: tab, background: false) }
        case .copyLinkAddress, .saveImage, .copyImage: break
        }
    }
}
