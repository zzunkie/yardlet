import Foundation
@preconcurrency import WebView2Core
@preconcurrency import WindowsFoundation

enum WebPageCookies {
    struct Place: Hashable {
        var name: String
        var domain: String
        var path: String
    }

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

    static func count(_ stored: [Place], replacing before: [Place], with cookies: [BrowserImportedCookie]) -> Int {
        let leaving = Set(before).subtracting(cookies.map { Place(name: $0.name, domain: $0.domain, path: $0.path) })
        return stored.count { !leaving.contains($0) }
    }

    @MainActor
    static func replace(_ sites: [String], with cookies: [BrowserImportedCookie],
                        in manager: CoreWebView2CookieManager) async throws -> Int {
        let before = try await stored(for: sites, in: manager)
        do {
            for (cookie, _) in before { try manager.deleteCookie(cookie) }
            for cookie in cookies {
                guard let made = try? manager.createCookie(cookie.name, cookie.value, cookie.domain, cookie.path),
                      (try? WebViewCalls.fill(made, from: cookie)) != nil else { continue }
                try? manager.addOrUpdateCookie(made)
            }
            let after = try await stored(for: sites, in: manager), names = Set(cookies.map(\.name))
            guard names.isEmpty || after.contains(where: { names.contains($0.place.name) }) else {
                throw BrowserLoginImport.Failure.hostDidNotAnswer
            }
            return count(after.map(\.place), replacing: before.map(\.place), with: cookies)
        } catch {
            for (cookie, _) in before { try? manager.addOrUpdateCookie(cookie) }
            throw error
        }
    }

    @MainActor
    private static func stored(for sites: [String], in manager: CoreWebView2CookieManager) async throws
        -> [(cookie: CoreWebView2Cookie, place: Place)] {
        guard let all = try await manager.getCookiesAsync("")?.get() else { return [] }
        return try (0..<all.size).compactMap { all.getAt($0) }.map { ($0, try WebViewCalls.place(of: $0)) }.filter { _, place in
            sites.contains { BrowserLoginImport.covers($0, place.domain) }
        }
    }
}
