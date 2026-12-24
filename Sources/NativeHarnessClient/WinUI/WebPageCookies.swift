import Foundation
@preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation

enum WebPageCookies {
    static let longestLife: TimeInterval = 400 * 86_400

    static func expires(_ cookie: BrowserImportedCookie, now: Date = Date()) -> Double? {
        cookie.expires.map {
            min(Double($0 - BrowserLoginImport.chromiumEpochOffset) / 1_000_000, now.timeIntervalSince1970 + longestLife)
        }
    }

    static func sameSite(_ value: Int) -> CoreWebView2CookieSameSiteKind {
        switch value {
        case 1: .none
        case 3: .strict
        default: .lax
        }
    }

    @MainActor
    static func replace(_ sites: [String], with cookies: [BrowserImportedCookie],
                        in manager: CoreWebView2CookieManager) async throws -> Int {
        for cookie in try await stored(for: sites, in: manager) { try manager.deleteCookie(cookie) }
        for cookie in cookies {
            guard let made = try? manager.createCookie(cookie.name, cookie.value, cookie.domain, cookie.path) else { continue }
            made.isSecure = cookie.secure
            made.isHttpOnly = cookie.httpOnly
            made.sameSite = sameSite(cookie.sameSite)
            if let expires = expires(cookie) { made.expires = expires }
            try? manager.addOrUpdateCookie(made)
        }
        let count = try await stored(for: sites, in: manager).count
        guard count > 0 || cookies.isEmpty else { throw BrowserLoginImport.Failure.hostDidNotAnswer }
        return count
    }

    @MainActor
    private static func stored(for sites: [String], in manager: CoreWebView2CookieManager) async throws -> [CoreWebView2Cookie] {
        guard let all = try await manager.getCookiesAsync("")?.get() else { return [] }
        return (0..<all.size).compactMap { all.getAt($0) }.filter { cookie in
            sites.contains { BrowserLoginImport.covers($0, cookie.domain) }
        }
    }
}
