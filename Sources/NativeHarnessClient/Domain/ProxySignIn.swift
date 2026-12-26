import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum ProxySignIn {
    private static let marks = [
        "proxy authentication required", "proxy authorization required", "proxy response (407)",
        "connect tunnel failed, response 407", "http code 407 from proxy",
    ]

    static var words: String { L10n.string("The network's proxy wants a sign-in, which Yardlet can't give.") }

#if os(Windows)
    static var settingsWords: String { L10n.string("This PC's proxy settings couldn't be used. Check them in Windows' settings.") }
#endif

    static func isWanted(_ message: String) -> Bool {
        let text = message.lowercased()
        return marks.contains(where: text.contains)
    }

    static func named(_ error: any Error) -> any Error {
        guard let error = error as? URLError, isWanted((error as NSError).localizedDescription) else { return error }
        return URLError(error.code, userInfo: [NSLocalizedDescriptionKey: words])
    }
}
