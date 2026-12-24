import Foundation

@MainActor
final class QABrowserCookieCheck {
    private let client: BrowserHostClient
    private let folder: URL
    private let report: (String, Bool, String) -> Void

    init(client: BrowserHostClient, folder: URL, report: @escaping (String, Bool, String) -> Void) {
        self.client = client
        self.folder = folder
        self.report = report
    }

    private static func cookie(_ name: String, _ domain: String, sameSite: Int = 0, httpOnly: Bool = false,
                               expires: Date? = nil) -> BrowserImportedCookie {
        BrowserImportedCookie(name: name, value: "\(name) of \(domain)", domain: domain, path: "/", secure: true, httpOnly: httpOnly,
                              sameSite: sameSite, priority: 0, expires: expires.map {
                                  Int64($0.timeIntervalSince1970 * 1_000_000) + BrowserLoginImport.chromiumEpochOffset
                              })
    }

    func run() async {
        let profiles = AppBrowser.shared.profiles, task = UUID()
        guard let made = profiles.addNamedProfile(name: "가져오기 검사") else { return report("a profile is made", false, "") }
        profiles.choose(.named(made.id), for: task)
        let target = [client.profileForSession?(task)], tomorrow = Date().addingTimeInterval(86_400)
        _ = try? await client.importCookies([Self.cookie("old", ".example.test"), Self.cookie("kept", "other.test")],
                                            sites: ["example.test", "other.test"], into: target)
        let count = (try? await client.importCookies([
            Self.cookie("SID", "accounts.example.test", sameSite: 3, httpOnly: true, expires: tomorrow),
            Self.cookie("SID", ".example.test"), Self.cookie("__Host-id", "accounts.example.test", sameSite: 2),
            Self.cookie("cross", ".example.test", sameSite: 1)
        ], sites: ["example.test"], into: target)) ?? []
        guard let tab = try? client.openTab(forSession: task, url: folder.appending(path: "first.html").absoluteString,
                                            viewport: BrowserViewport(width: 800, height: 600, scale: 1)) else {
            return report("a page opens in the profile", false, "")
        }
        _ = await wait { !tab.title.isEmpty && !tab.isLoading }
        let told = await cookies(["https://accounts.example.test/", "https://other.test/"], in: tab)
        let wanted = [".example.test SID session Lax", ".example.test cross session None", "accounts.example.test SID kept Strict locked",
                      "accounts.example.test __Host-id session Lax", "other.test kept session Lax"].sorted()
        report("sign-ins from another browser are taken in", count == [4] && told == wanted, "\(count), \(told.joined(separator: "; "))")
        let beside = await cookies(["https://www.example.test/"], in: tab)
        report("a host's own cookie stays with its host", beside.count == 2, beside.joined(separator: "; "))
        client.closeTabs(forSession: task)
        AppBrowser.shared.removeNamedProfile(made.id)
    }

    private func cookies(_ addresses: [String], in tab: BrowserTab) async -> [String] {
        let answer = try? await tab.devTools.send("Network.getCookies", ["urls": .array(addresses.map(JSONValue.string))],
                                                  timeout: .seconds(8))
        return (answer?["cookies"]?.arrayValue ?? []).map { cookie in
            [cookie["domain"]?.stringValue, cookie["name"]?.stringValue, cookie["session"]?.boolValue == true ? "session" : "kept",
             cookie["sameSite"]?.stringValue ?? "no rule", cookie["httpOnly"]?.boolValue == true ? "locked" : nil]
                .compactMap(\.self).joined(separator: " ")
        }.sorted()
    }

    private func wait(_ seconds: Double = 8, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(seconds * 1000))
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return true
    }
}
