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
    private static let accountCookies = ["qa_accounts", "qa_seen"] + (1...30).map { String(format: "qa_s%02d", $0) }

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
        if CommandLine.arguments.contains("--ui-fixture-isolation-cache") {
            await boundsEachProfilesCache()
            return await finish()
        }
        if CommandLine.arguments.contains("--ui-fixture-isolation-shapes") {
            await removesTheOldCopysDomainCookies()
            return await finish()
        }
        if CommandLine.arguments.contains("--ui-fixture-isolation-profiles") {
            await keepsTheProfilesThePersonChooses()
            return await finish()
        }
        await keepsTheProfilesThePersonChooses()
        await removesTheOldCopysDomainCookies()
        await boundsEachProfilesCache()
        let earlier = await sharesEarlierProfiles()
        await removesProfilesWhileTheHostRuns(base + "isolation", earlier: earlier)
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

    private func removesProfilesWhileTheHostRuns(_ page: String, earlier: (kept: UUID, moved: UUID)?) async {
        let host = MacBrowserHost.shared
        let owner = UUID()
        guard let ownerResult = await namedTab(owner, page),
              let openResult = await namedTab(UUID(), page),
              let closingResult = await namedTab(UUID(), page),
              let pid = host.process?.processIdentifier else {
            return check("removal while the host runs: the tabs load", false, "no tab")
        }
        let ownerTab = ownerResult.tab
        let openSession = openResult.tab.session, closingSession = closingResult.tab.session
        let openFolderName = BrowserTaskProfiles.namedFolderPrefix + openResult.profile.id.uuidString
        let closingFolderName = BrowserTaskProfiles.namedFolderPrefix + closingResult.profile.id.uuidString
        let closingFolder = profiles.folder(named: closingFolderName)
        _ = await value(ownerTab, "document.cookie = 'stay=A; path=/; max-age=3600'; 1")
        let heldBefore = BrowserProfileFolderUse.keys(of: [closingFolderName: closingFolder], openInTreeOf: pid)
            .contains(closingFolderName)
        host.removeNamedProfile(closingResult.profile.id)
        let closingGone = await waitUntil(.seconds(90)) { !self.profiles.profileFolderExists(closingFolderName) }
        let removing = host.paths.root.appending(path: BrowserTaskProfiles.removingFolderName).path(percentEncoded: false)
        let deleted = await waitUntil(.seconds(30)) { !FileManager.default.fileExists(atPath: removing) }
        let openStayed = profiles.profileFolderExists(openFolderName) && client.isHostRunning
        check("removal while the host runs: a removed named profile's folder goes, one still in use stays",
              heldBefore && closingGone && deleted && openStayed,
              "held before \(heldBefore), gone \(closingGone), deleted \(deleted), open stayed \(openStayed)")

        host.removeNamedProfile(openResult.profile.id)
        let openGone = await waitUntil(.seconds(90)) { !self.profiles.profileFolderExists(openFolderName) }
        _ = await value(ownerTab, "document.cookie = 'after=A; path=/; max-age=3600'; 1")
        let ownerFolderName = BrowserTaskProfiles.namedFolderPrefix + ownerResult.profile.id.uuidString
        let ownerCookies = await cookies(ownerTab)
        check("removal while the host runs: the other goes once removed, and a kept named profile stays with its cookies",
              openGone && profiles.profileFolderExists(ownerFolderName) && ownerCookies.contains("stay=A")
                && ownerCookies.contains("after=A"),
              "gone \(openGone), owner \(ownerCookies)")
        host.removeNamedProfile(ownerResult.profile.id)
        client.closeTabs(forSession: owner)
        if let openSession { client.closeTabs(forSession: openSession) }
        if let closingSession { client.closeTabs(forSession: closingSession) }

        client.terminateHost()
        _ = await waitUntil(.seconds(20)) { !self.client.isHostRunning }
        try? await Task.sleep(for: .seconds(1))
        let left = profiles.unusedFolders(keeping: Set([owner] + (earlier.map { [$0.kept, $0.moved] } ?? [])))
        check("when the host ends, removed named profiles' folders are gone",
              left.allSatisfy { !$0.hasPrefix(BrowserTaskProfiles.namedFolderPrefix) || !profiles.profileFolderExists($0) },
              "left \(left.count)")
    }

    private static let cacheCap: Int64 = 80 << 20

    private func boundsEachProfilesCache() async {
        let page = base + "isolation"
        let defaultFolder = MacBrowserHost.shared.paths.profile
        let earlier = Self.allocatedBytes(in: defaultFolder.appending(path: "Cache"))
        let a = UUID(), b = UUID()
        guard let baseline = try? client.openTab(url: page, viewport: .offscreenDefault), await loaded(baseline, page),
              let resultA = await namedTab(a, page), let resultB = await namedTab(b, page) else {
            return check("cache: the default profile's and two named profiles' pages load", false, "no tab")
        }
        let tabA = resultA.tab, tabB = resultB.tab
        let folderA = profiles.folder(named: BrowserTaskProfiles.namedFolderPrefix + resultA.profile.id.uuidString)
        let folderB = profiles.folder(named: BrowserTaskProfiles.namedFolderPrefix + resultB.profile.id.uuidString)
        let tabs: [(name: String, tab: BrowserTab, folder: URL)] = [
            ("default", baseline, defaultFolder), ("A", tabA, folderA), ("B", tabB, folderB)
        ]
        let run = UUID().uuidString.prefix(8)
        for (name, tab, _) in tabs {
            _ = await value(tab, "document.cookie = 'qa_cache=\(name)-\(run); path=/; max-age=3600'; "
                            + "localStorage.setItem('qa_cache', '\(name)-\(run)'); 1")
        }
        let responses = Int(Self.cacheCap * 2 / (2 << 20))
        var fetched: [String] = []
        for (name, tab, _) in tabs {
            let result = try? await tab.devTools.send("Runtime.evaluate", [
                "expression": .string("""
                    (async () => {
                      let bytes = 0;
                      for (let i = 0; i < \(responses); i++) {
                        bytes += (await (await fetch('/cacheable/\(run)/\(name)/' + i)).arrayBuffer()).byteLength;
                      }
                      const last = await fetch('/cacheable/\(run)/\(name)/\(responses - 1)', {cache: 'only-if-cached', mode: 'same-origin'});
                      return bytes + ' ' + last.status;
                    })()
                    """),
                "awaitPromise": .bool(true), "returnByValue": .bool(true)
            ], timeout: .seconds(120))
            fetched.append("\(name) \(result?["result"]?["value"]?.stringValue ?? "failed")")
        }
        _ = await waitUntil(.seconds(20)) {
            tabs.allSatisfy { Self.allocatedBytes(in: $0.folder.appending(path: "Cache")) <= Self.cacheCap }
        }
        let sizes = tabs.map { ($0.name, Self.allocatedBytes(in: $0.folder.appending(path: "Cache")),
                                Self.allocatedBytes(in: $0.folder.appending(path: "Code Cache"))) }
        let described = sizes.map { "\($0.0) Cache \($0.1 >> 20) MiB, Code Cache \($0.2 >> 20) MiB" }
        record["cache"] = .object([
            "capMiB": .number(Double(Self.cacheCap >> 20)), "defaultCacheBeforeMiB": .number(Double(earlier >> 20)),
            "afterMiB": .object(Dictionary(uniqueKeysWithValues: sizes.map { ($0.0, .number(Double($0.1 >> 20))) }))
        ])
        let full = Int64(responses) * (2 << 20)
        check("cache: each profile loads twice the cap of responses any cache may keep, the last answered from the cache, "
              + "and its disk cache stays under the cap",
              fetched.allSatisfy { $0.hasSuffix("\(full) 200") } && sizes.allSatisfy { $0.1 <= Self.cacheCap },
              "default profile's cache before \(earlier >> 20) MiB; fetched \(fetched); \(described)")
        var kept: [String] = []
        for (name, tab, _) in tabs {
            let stored = await value(tab, "document.cookie + ' ' + localStorage.getItem('qa_cache')")?.stringValue ?? ""
            kept.append("\(name) \(stored.contains("qa_cache=\(name)-\(run)") && stored.hasSuffix(" \(name)-\(run)"))")
        }
        check("cache: each profile keeps its cookie and localStorage through the cache's eviction",
              kept.allSatisfy { $0.hasSuffix("true") }, kept.joined(separator: ", "))
        baseline.close()
        for id in [resultA.profile.id, resultB.profile.id] { MacBrowserHost.shared.removeNamedProfile(id) }
        client.closeTabs(forSession: a)
        client.closeTabs(forSession: b)
    }

    private func removesTheOldCopysDomainCookies() async {
        let site = base.replacingOccurrences(of: "localhost", with: "qa.localhost")
        let login = site + "shapes/login"
        let task = UUID()
        guard let tab = await taskTab(task, site + "isolation") else { return }
        profiles.simulateLegacyOwnProfile(for: task)
        let taskFolder = profiles.folder(for: profiles.key(for: task))
        try? FileManager.default.createDirectory(at: taskFolder, withIntermediateDirectories: true)
        let defaultCookies = MacBrowserHost.shared.paths.profile.appending(path: "Cookies")
        let taskCookies = taskFolder.appending(path: "Cookies")
        for suffix in ["", "-journal", "-wal"] {
            let src = defaultCookies.deletingLastPathComponent().appending(path: "Cookies" + suffix)
            let dst = taskCookies.deletingLastPathComponent().appending(path: "Cookies" + suffix)
            try? FileManager.default.copyItem(at: src, to: dst)
        }
        for name in ["qa_npw", "qa_prb"] {
            for domain in ["qa.localhost", ".qa.localhost"] {
                _ = try? await tab.devTools.send("Network.deleteCookies", ["name": .string(name), "domain": .string(domain)])
            }
        }
        _ = try? await tab.devTools.send("Network.setCookies", ["cookies": .array(["qa_npw", "qa_prb"].map { name -> JSONValue in
            .object(["name": .string(name), "value": .string("OLD"), "url": .string(site), "domain": .string(".qa.localhost"),
                     "path": .string("/"), "httpOnly": .bool(true), "expires": .number(Date().timeIntervalSince1970 + 3600)])
        })])
        let before = await shapesSignIn(tab, login)
        let sent = try? await tab.devTools.send("Network.getCookies", ["urls": .array([.string(login)])], timeout: .seconds(10))
        let sentBefore = (sent?["cookies"]?.arrayValue ?? []).compactMap { cookie -> String? in
            guard let name = cookie["name"]?.stringValue, name.hasPrefix("qa_") else { return nil }
            return "\(name) \(cookie["domain"]?.stringValue ?? "?") \(cookie["value"]?.stringValue == "OLD" ? "OLD" : "site's")"
        }
        var shapes: [String: JSONValue] = ["before": before.json, "sentBefore": .array(sentBefore.map(JSONValue.string))]
        record["shapes"] = .object(shapes)
        check("shapes: the old copy's domain cookies keep the site from showing its password field and from signing in",
              before.passwordless && before.passwordlessAfterShow && !before.signedIn,
              "\(Self.describe(before.json)), the sign-in page gets \(sentBefore)")

        client.closeTabs(forSession: task)
        client.terminateHost()
        _ = await waitUntil(.seconds(20)) { !self.client.isHostRunning }
        try? await Task.sleep(for: .seconds(1))
        try? FileManager.default.removeItem(at: MacBrowserHost.shared.paths.root.appending(path: BrowserCookieCopyRepair.recordName))
        guard let again = await taskTab(task, site + "isolation") else { return }
        let after = await shapesSignIn(again, login)
        let all = try? await again.devTools.send("Network.getAllCookies", [:], timeout: .seconds(10))
        let left = (all?["cookies"]?.arrayValue ?? []).compactMap { cookie -> String? in
            guard let name = cookie["name"]?.stringValue, ["qa_npw", "qa_prb"].contains(name),
                  let domain = cookie["domain"]?.stringValue, domain.hasSuffix("qa.localhost") else { return nil }
            return "\(name) \(domain)"
        }.sorted()
        shapes["after"] = after.json
        record["shapes"] = .object(shapes)
        check("shapes: once the cleanup removes them, the site shows its password field and signs in",
              !after.passwordless && after.signedIn && left == ["qa_prb qa.localhost"],
              "\(Self.describe(after.json)), qa.localhost holds \(left)")
        client.closeTabs(forSession: task)
    }

    private func sharesEarlierProfiles() async -> (kept: UUID, moved: UUID)? {
        let page = base + "isolation", only = "https://only.qa-earlier.test/"
        let x = UUID(), y = UUID()
        guard let home = try? client.openTab(url: page, viewport: .offscreenDefault), await loaded(home, page),
              let resultX = await namedTab(x, page), let resultY = await namedTab(y, page) else {
            check("earlier profiles: the tabs load", false, "no tab")
            return nil
        }
        let tabX = resultX.tab, tabY = resultY.tab
        _ = try? await home.devTools.send("Network.deleteCookies",
                                          ["name": .string("qa_earlier"), "domain": .string("only.qa-earlier.test")])
        _ = await value(home, "document.cookie = 'qa_mine=DEFAULT; path=/; max-age=3600'; 1")
        _ = await value(tabX, "document.cookie = 'qa_mine=X; path=/; max-age=3600'; 1")
        _ = await value(tabY, "document.cookie = 'qa_mine=Y; path=/; max-age=3600'; 1")
        _ = try? await tabY.devTools.send("Network.setCookie", [
            "name": .string("qa_earlier"), "value": .string("Y"), "url": .string(only), "path": .string("/"), "secure": .bool(true),
            "httpOnly": .bool(true), "expires": .number(Date().timeIntervalSince1970 + 3600)
        ])

        let keyX = profiles.key(for: x), keyY = profiles.key(for: y)
        for task in [x, y] { client.closeTabs(forSession: task) }
        MacBrowserHost.shared.removeNamedProfile(resultX.profile.id)
        MacBrowserHost.shared.removeNamedProfile(resultY.profile.id)
        home.close()
        client.terminateHost()
        _ = await waitUntil(.seconds(20)) { !self.client.isHostRunning }
        try? await Task.sleep(for: .seconds(1))

        let xNamedFolder = profiles.folder(named: BrowserTaskProfiles.namedFolderPrefix + resultX.profile.id.uuidString)
        let yNamedFolder = profiles.folder(named: BrowserTaskProfiles.namedFolderPrefix + resultY.profile.id.uuidString)
        let xTaskFolder = profiles.folder(for: keyX)
        let yTaskFolder = profiles.folder(for: keyY)
        for (named, task) in [(xNamedFolder, xTaskFolder), (yNamedFolder, yTaskFolder)] {
            if FileManager.default.fileExists(atPath: named.path(percentEncoded: false)) {
                try? FileManager.default.moveItem(at: named, to: task)
            } else {
                try? FileManager.default.createDirectory(at: task, withIntermediateDirectories: true)
            }
        }
        profiles.simulateLegacyOwnProfile(for: x)
        profiles.simulateLegacyOwnProfile(for: y)

        let started = Date()
        profiles.restoreEarlierProfiles(emptying: [keyY])

        guard let again = try? client.openTab(url: page, viewport: .offscreenDefault), await loaded(again, page),
              let againX = await taskTab(x, page), let againY = await taskTab(y, page) else {
            check("earlier profiles: the tabs load again", false, "no tab")
            return nil
        }
        let fromDefault = await sentCookies(again, only), fromY = await sentCookies(againY, only)
        let mineX = await sentCookies(againX, page)["qa_mine"], mineY = await sentCookies(againY, page)["qa_mine"]
        let xHasFolder = profiles.folderExists(keyX), yHasFolder = profiles.folderExists(keyY)
        check("earlier profiles: one that signed in itself stays its task's; one of copies moves its task to the default "
              + "profile, which first takes, as stored, the sites it had none of",
              xHasFolder && !yHasFolder && mineX == ["X"] && mineY == ["DEFAULT"]
                && fromDefault["qa_earlier"] == ["Y"] && fromY["qa_earlier"] == ["Y"],
              "X folder \(xHasFolder) \(mineX ?? []), Y folder \(yHasFolder) \(mineY ?? []), "
                + "default \(fromDefault), Y \(fromY)")
        let trash = URL(filePath: NSHomeDirectory()).appending(path: ".Trash")
        let recent = ((try? FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { ((try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) >= started.addingTimeInterval(-1) }
        let backups = recent.filter { $0.lastPathComponent.hasPrefix("Yardlet cookie backup ")
            && FileManager.default.fileExists(atPath: $0.appending(path: "Default/Cookies").path(percentEncoded: false)) }
        let setAside = recent.filter { $0.lastPathComponent.hasPrefix("Yardlet task profiles ")
            && FileManager.default.fileExists(atPath: $0.appending(path: "Task-\(keyY)/Cookies").path(percentEncoded: false)) }
        let logged = ((try? String(contentsOf: MacBrowserHost.shared.paths.log.deletingLastPathComponent()
            .appending(path: "sign-ins.log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").last { $0.contains("tasks share the default profile") }.map(String.init) ?? ""
        check("earlier profiles: the default profile's cookies go to the Trash before it changes, the moved task's folder goes "
              + "there whole, and the log says how many moved",
              !backups.isEmpty && setAside.count == 1 && !profiles.folderExists(keyY)
                && logged.contains("task profiles moved to it, their folders to the Trash (\(setAside.first?.lastPathComponent ?? "?"))")
                && logged.contains("sites it had no cookie of"),
              "backups \(backups.map(\.lastPathComponent)), set aside \(setAside.map(\.lastPathComponent)), log \(logged)")
        for task in [x, y] { client.closeTabs(forSession: task) }
        _ = try? await again.devTools.send("Network.deleteCookies",
                                           ["name": .string("qa_earlier"), "domain": .string("only.qa-earlier.test")])
        again.close()
        return (x, y)
    }

    private struct ShapesSignIn {
        var passwordless = false, passwordlessAfterShow = false, signedIn = false

        var json: JSONValue {
            .object(["passwordless": .bool(passwordless), "passwordlessAfterShow": .bool(passwordlessAfterShow),
                     "signedIn": .bool(signedIn)])
        }
    }

    private func shapesSignIn(_ tab: BrowserTab, _ login: String) async -> ShapesSignIn {
        var result = ShapesSignIn()
        _ = await value(tab, "location.href = '\(login)'; 1")
        guard await loaded(tab, login) else { return result }
        result.passwordless = await value(tab, "window.qa.shapes.passwordless")?.boolValue == true
        result.passwordlessAfterShow = result.passwordless
        if result.passwordless {
            _ = await value(tab, "window.qaBeforeShow = true; document.querySelector('#show').click(); 1")
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(200))
                if !tab.isLoading, await value(tab, "window.qaBeforeShow === undefined && !!window.qa")?.boolValue == true { break }
            }
            result.passwordlessAfterShow = await value(tab, "window.qa.shapes.passwordless")?.boolValue == true
        }
        _ = await value(tab, "document.querySelector('#user').value = 'qa'; document.querySelector('form').submit(); 1")
        _ = await waitUntil(.seconds(10)) {
            !tab.isLoading && (tab.currentURL?.contains("/shapes/account") == true || tab.currentURL?.contains("weird") == true)
        }
        result.signedIn = tab.currentURL?.contains("/shapes/account") == true
        return result
    }

    private func namedTab(_ session: UUID, _ url: String) async
        -> (tab: BrowserTab, profile: BrowserTaskProfiles.NamedProfile)?
    {
        guard let first = await taskTab(session, url) else { return nil }
        guard let named = profiles.addNamedProfile(name: "QA " + session.uuidString.prefix(6)) else { return nil }
        MacBrowserHost.shared.chooseProfile(.named(named.id), for: session)
        guard let tab = await reopened(session, from: first, url) else { return nil }
        return (tab, named)
    }

    private func sentCookies(_ tab: BrowserTab, _ url: String) async -> [String: [String]] {
        let list = try? await tab.devTools.send("Network.getCookies", ["urls": .array([.string(url)])], timeout: .seconds(10))
        var sent: [String: [String]] = [:]
        for cookie in list?["cookies"]?.arrayValue ?? [] {
            guard let name = cookie["name"]?.stringValue, name.contains("qa_") else { continue }
            sent[name, default: []].append(cookie["value"]?.stringValue ?? "?")
        }
        return sent
    }

    private func personClick(_ tab: BrowserTab, _ selector: String) async {
        let rect = await value(tab, "(() => { const r = document.querySelector('\(selector)').getBoundingClientRect(); "
                               + "return [r.left + r.width / 2, r.top + r.height / 2]; })()")
        guard let point = rect?.arrayValue, point.count == 2, let x = point[0].doubleValue, let y = point[1].doubleValue else {
            return check("the page shows \(selector)", false, "not found")
        }
        tab.send(.focus(tab: tab.id, isFocused: true))
        tab.send(.mouse(tab: tab.id, input: BrowserMouseInput(kind: .down, x: x, y: y, button: .left)))
        tab.send(.mouse(tab: tab.id, input: BrowserMouseInput(kind: .up, x: x, y: y, button: .left)))
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func phase(_ name: String) async {
        try? JSONEncoder().encode(JSONValue.object(["name": .string(name)]))
            .write(to: output.appending(path: "markers/\(name).json"))
        try? await Task.sleep(for: .seconds(6))
    }

    private nonisolated static func allocatedBytes(in folder: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    private static func describe(_ value: JSONValue?) -> String {
        guard let value, let data = try? JSONEncoder().encode(value) else { return "none" }
        return String(decoding: data, as: UTF8.self)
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
