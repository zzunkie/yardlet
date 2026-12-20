#if DEBUG
import AppKit
import Foundation
import YardletAgentTools

@MainActor
final class BrowserHostIsolationQA {
    private let output: URL
    private let base: String
    private var record: [String: JSONValue] = [:]
    private var checks: [JSONValue] = []
    private var client: BrowserHostClient { MacBrowserHost.shared.client }
    private var profiles: BrowserTaskProfiles { MacBrowserHost.shared.profiles }
    private static let passkeyKey = "qa-metadata-key-not-real"

    init(output: URL, base: String) {
        self.output = output
        self.base = base.replacingOccurrences(of: "127.0.0.1", with: "localhost")
    }

    func run() async {
        try? FileManager.default.createDirectory(at: output.appending(path: "markers"), withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(3))
        let defaultPreferences = MacBrowserHost.shared.paths.profile.appending(path: "Preferences")
        try? FileManager.default.createDirectory(at: MacBrowserHost.shared.paths.profile, withIntermediateDirectories: true)
        var preferences = (try? Data(contentsOf: defaultPreferences))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        var webauthn = preferences["webauthn"] as? [String: Any] ?? [:]
        webauthn["touchid"] = ["metadata_secret": Self.passkeyKey]
        preferences["webauthn"] = webauthn
        try? JSONSerialization.data(withJSONObject: preferences).write(to: defaultPreferences)
        await keepsTheProfilesThePersonChooses()
        await finish()
    }

    private func keepsTheProfilesThePersonChooses() async {
        let page = base + "isolation"
        let host = MacBrowserHost.shared
        let root = host.paths.root
        let shared = UUID(), first = UUID(), second = UUID(), temporary = UUID()
        guard let sharedTab = await taskTab(shared, page),
              let named = profiles.addNamedProfile(name: "QA " + UUID().uuidString.prefix(6)) else {
            return check("profiles the person chooses: the shared tab loads and a profile is made", false, "no tab or profile")
        }
        _ = await value(sharedTab, "document.cookie = 'qa_jar=S; path=/; max-age=3600'; localStorage.setItem('qa_jar', 'S'); 1")
        let folder = root.appending(path: BrowserTaskProfiles.namedFolderPrefix + named.id.uuidString)
        let foldersBefore = Set((try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? [])

        guard let before = await taskTab(first, page) else { return }
        host.chooseProfile(.named(named.id), for: first)
        let departure = client.departure(of: before.id)?.departure
        guard let firstTab = await reopened(first, from: before, page) else {
            return check("a task the person puts in a named profile opens its tabs again there", false, "no tab")
        }
        let startCookies = await cookies(firstTab)
        let startStore = await value(firstTab, "localStorage.getItem('qa_jar')")
        let preferences = (try? Data(contentsOf: folder.appending(path: "Preferences")))
            .flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
        let key = preferences?["webauthn"]?["touchid"]?["metadata_secret"]?.stringValue
        check("a task the person puts in a named profile opens its tab again in Browser/Profile-<UUID>, which starts empty "
              + "but for the Touch ID key",
              departure == .reopened(key: before.key, cause: .profileChanged)
                && FileManager.default.fileExists(atPath: folder.path(percentEncoded: false))
                && !startCookies.contains("qa_jar") && startStore == .null && key == Self.passkeyKey,
              "\(String(describing: departure)), cookies \(startCookies), store \(String(describing: startStore)), key "
                + (key == nil ? "missing" : key == Self.passkeyKey ? "copied" : "other"))

        _ = await value(firstTab, "document.cookie = 'qa_jar=N; path=/; max-age=3600'; localStorage.setItem('qa_jar', 'N'); 1")
        profiles.choose(.named(named.id), for: second)
        guard let secondTab = await taskTab(second, page) else { return }
        let secondCookies = await cookies(secondTab), sharedCookies = await cookies(sharedTab)
        let secondStore = await value(secondTab, "localStorage.getItem('qa_jar')")
        let sharedStore = await value(sharedTab, "localStorage.getItem('qa_jar')")
        check("tasks in one named profile share its cookies and storage, the shared profile keeps its own",
              secondCookies.contains("qa_jar=N") && secondStore == .string("N") && sharedCookies.contains("qa_jar=S")
                && !sharedCookies.contains("qa_jar=N") && sharedStore == .string("S"),
              "second \(secondCookies) \(String(describing: secondStore)) / shared \(sharedCookies) "
                + "\(String(describing: sharedStore))")

        profiles.choose(.temporary, for: temporary)
        guard let privateTab = await taskTab(temporary, page) else { return }
        let privateStart = await cookies(privateTab)
        let privateStore = await value(privateTab, "localStorage.getItem('qa_jar')")
        _ = await value(privateTab, "document.cookie = 'qa_jar=T; path=/; max-age=3600'; localStorage.setItem('qa_jar', 'T'); 1")
        let privateSet = await cookies(privateTab)
        for tab in client.tabs(forSession: temporary) { client.closeTab(tab) }
        try? await Task.sleep(for: .seconds(1))
        guard let privateAgain = await taskTab(temporary, page) else { return }
        let privateLater = await cookies(privateAgain)
        let privateLaterStore = await value(privateAgain, "localStorage.getItem('qa_jar')")
        let foldersAfter = Set((try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? [])
        let made = foldersAfter.subtracting(foldersBefore).subtracting([folder.lastPathComponent]).filter {
            FileManager.default.fileExists(atPath: root.appending(path: $0).appending(path: "Preferences").path(percentEncoded: false))
        }
        let logs = [host.paths.log, host.paths.log.deletingLastPathComponent().appending(path: "chromium.log")]
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        let sharedKey = (try? Data(contentsOf: host.paths.profile.appending(path: "Preferences")))
            .flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }?["webauthn"]?["touchid"]?["metadata_secret"]?
            .stringValue
        check("a Private task starts with no cookies or storage, keeps what it sets while its tabs are open, loses it when "
              + "they close, makes no folder, and sets a Touch ID key of its own without changing the shared profile's",
              !privateStart.contains("qa_jar") && privateStore == .null && privateSet.contains("qa_jar=T")
                && !privateLater.contains("qa_jar") && privateLaterStore == .null && made.isEmpty
                && !logs.contains("metadata_secret not set") && sharedKey == Self.passkeyKey && profiles.choice(for: temporary) == .temporary,
              "start \(privateStart) \(String(describing: privateStore)), set \(privateSet), after closing \(privateLater) "
                + "\(String(describing: privateLaterStore)), new folders \(made.sorted()), shared key "
                + (sharedKey == Self.passkeyKey ? "unchanged" : "changed"))
        client.closeTabs(forSession: temporary)

        host.keptTasks = { [shared, first, second, temporary] }
        host.removeNamedProfile(named.id)
        let movedFirst = await reopened(first, from: firstTab, page), movedSecond = await reopened(second, from: secondTab, page)
        var movedCookies = ""
        if let movedFirst { movedCookies = await cookies(movedFirst) }
        client.closeTabs(forSession: first)
        client.closeTabs(forSession: second)
        let gone = await waitUntil(.seconds(90)) { !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) }
        check("deleting a named profile moves its tasks' tabs to the shared profile, and its folder goes once they close",
              movedFirst != nil && movedSecond != nil && movedCookies.contains("qa_jar=S") && gone
                && profiles.choice(for: first) == .shared,
              "moved \(movedFirst != nil) \(movedSecond != nil), cookies \(movedCookies), folder gone \(gone)")
        client.closeTabs(forSession: shared)
    }

    private func reopened(_ session: UUID, from first: BrowserTab, _ url: String) async -> BrowserTab? {
        let ready = await waitUntil(.seconds(20)) {
            guard let tab = self.client.tab(forSession: session) else { return false }
            return tab !== first && tab.currentURL == url && !tab.isLoading
        }
        return ready ? client.tab(forSession: session) : nil
    }

    private func taskTab(_ session: UUID, _ url: String) async -> BrowserTab? {
        guard let tab = try? client.openTab(forSession: session, url: url, viewport: .offscreenDefault), await loaded(tab, url) else {
            check("a task's tab loads (\(session.uuidString.prefix(8)))", false, "not loaded")
            return nil
        }
        return tab
    }

    private func loaded(_ tab: BrowserTab, _ url: String) async -> Bool {
        await waitUntil(.seconds(20)) { tab.currentURL == url && !tab.isLoading }
    }

    private func value(_ tab: BrowserTab, _ expression: String) async -> JSONValue? {
        let result = try? await tab.devTools.send("Runtime.evaluate", [
            "expression": .string(expression), "returnByValue": .bool(true)
        ], timeout: .seconds(10))
        return result?["result"]?["value"]
    }

    private func cookies(_ tab: BrowserTab) async -> String {
        await value(tab, "document.cookie")?.stringValue ?? ""
    }

    private func waitUntil(_ timeout: Duration, _ condition: @escaping @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    private func check(_ name: String, _ ok: Bool, _ detail: String) {
        checks.append(.object(["check": .string(name), "ok": .bool(ok), "detail": .string(String(detail.prefix(600)))]))
        write()
    }

    private func write() {
        record["checks"] = .array(checks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(JSONValue.object(record)).write(to: output.appending(path: "result.json"), options: .atomic)
    }

    private func finish() async {
        write()
        try? "done".write(to: output.appending(path: "markers/finished"), atomically: true, encoding: .utf8)
        client.terminateHost()
        try? await Task.sleep(for: .seconds(1))
        endBrowserQA(checks: checks)
    }
}
#endif
