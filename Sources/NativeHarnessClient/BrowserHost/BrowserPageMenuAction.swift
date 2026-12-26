import Foundation

enum BrowserPageMenuAction: Equatable {
    case openLinkInNewTab(String)
    case copyLinkAddress(String)
    case openImageInNewTab(String)
    case saveImage(String)
    case copyImage(String)
    case searchWeb(String)

    static let searchTitleLength = 32

    static func actions(for menu: BrowserContextMenu, pageURL: String?) -> [BrowserPageMenuAction] {
        var actions: [BrowserPageMenuAction] = []
        if let link = menu.linkURL, mayOpen(link, image: false, from: pageURL) {
            actions += [.openLinkInNewTab(link), .copyLinkAddress(link)]
        }
        if menu.isImage == true, let image = menu.sourceURL, mayOpen(image, image: true, from: pageURL) {
            actions += [.openImageInNewTab(image), .saveImage(image), .copyImage(image)]
        }
        let selection = (menu.selectionText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !selection.isEmpty {
            actions.append(.searchWeb(selection))
        }
        return actions
    }

    static func mayOpen(_ url: String, image: Bool, from pageURL: String?) -> Bool {
        switch scheme(of: url) {
        case "http", "https": true
        case "data": image
        case "file": scheme(of: pageURL ?? "") == "file"
        default: false
        }
    }

    private static func scheme(of url: String) -> String? {
        guard let colon = url.firstIndex(of: ":") else { return nil }
        let scheme = url[..<colon]
        guard let first = scheme.first, first.isASCII, first.isLetter,
              scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
        return scheme.lowercased()
    }

    var value: String {
        switch self {
        case .openLinkInNewTab(let value), .copyLinkAddress(let value), .openImageInNewTab(let value), .saveImage(let value),
             .copyImage(let value), .searchWeb(let value):
            value
        }
    }

    func mayRun(from pageURL: String?) -> Bool {
        switch self {
        case .openLinkInNewTab(let url), .copyLinkAddress(let url): Self.mayOpen(url, image: false, from: pageURL)
        case .openImageInNewTab(let url), .saveImage(let url), .copyImage(let url): Self.mayOpen(url, image: true, from: pageURL)
        case .searchWeb: true
        }
    }

    var title: String {
        switch self {
        case .openLinkInNewTab: L10n.string("Open Link in New Tab")
        case .copyLinkAddress: L10n.string("Copy Link Address")
        case .openImageInNewTab: L10n.string("Open Image in New Tab")
        case .saveImage: L10n.string("Save Image As…")
        case .copyImage: L10n.string("Copy Image")
        case .searchWeb(let text):
            L10n.format("Search Google for “%@”", Self.shortened(text))
        }
    }

    static func shortened(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > searchTitleLength ? String(line.prefix(searchTitleLength)) + "…" : line
    }
}
