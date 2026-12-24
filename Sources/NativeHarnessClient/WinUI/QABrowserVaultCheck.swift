import Foundation
import YardletAgentTools

@MainActor
final class QABrowserVaultCheck {
    static var pages: String? {
        ProcessInfo.processInfo.environment["YARDLET_QA_VAULT_PAGES"].flatMap { $0.isEmpty ? nil : $0 }
    }

    private static let username = "ada@example.test"
    private static let password = "qa-vault/Passw0rd+not real"
    private static let setup = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    private let base: String
    private let client: BrowserHostClient
    private let report: @MainActor (String, Bool, String) -> Void
    private let session = UUID()
    private let vault: VaultCenter
    private let tools: BrowserAgentTools

    init(base: String, client: BrowserHostClient, report: @escaping @MainActor (String, Bool, String) -> Void) {
        self.base = base
        self.client = client
        self.report = report
        vault = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore(), repository: InMemoryVaultRepository(), hmac: WindowsVault.hmac, isAllowedBuild: true))
        tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { client })
        tools.vault = vault
        tools.marksPicture = WindowsScreenshotMarks.marked
    }

    func run() async {
        let item = VaultItem(name: "QA sign-in", sites: [base], username: Self.username, policy: .always)
        let secret = VaultSecret(password: Self.password, oneTimeCode: OneTimeCodeSecret(setupText: Self.setup))
        guard (try? await vault.save(item, secret: secret)) != nil else {
            return report("vault: a test item is saved", false, "")
        }
        await signsIn()
        await keepsShownPasswordAway()
        await guardsAddresses()
        await fillsCodes()
        await makesPasswords()
        await refusesOtherSites()
        await marksTypedPasswords()
        tools.closeTab(for: session)
    }

    private func signsIn() async {
        let filled = await fill("Password", on: "/sign-in", submit: false)
        let user = await value("user.value"), pass = await value("pass.value")
        let after = await call(AgentToolCatalog.snapshot).text
        let script = await call(AgentToolCatalog.evaluate, ["function": .string("() => document.title")])
        let shot = await call(AgentToolCatalog.screenshot)
        report("vault: an agent's fill names the item and carries no value",
               !filled.isError && filled.text.contains("QA sign-in") && !filled.text.contains(Self.password), Self.short(filled))
        report("vault: the page has the username and password", user == Self.username && pass == Self.password, "")
        report("vault: a snapshot shows no value", after.contains("<redacted>") && !after.contains(Self.password), "")
        report("vault: scripts and pictures wait while a value is on the page", script.isError && shot.isError,
               "\(Self.short(script)) / \(Self.short(shot))")
        let sent = await fill("Password", on: "/sign-in", submit: true)
        let arrived = await waits { await self.value("location.pathname") == "/home" }
        let got = await received()
        report("vault: a submitted sign-in reaches the site", arrived && got["user"] == Self.username && got["pass"] == Self.password,
               Self.short(sent))
        let framed = await fill("Password", on: "/framed", submit: false)
        let inner = await value("document.getElementById('inner').contentDocument.getElementById('pass').value")
        report("vault: a sign-in in a frame of the site is filled", !framed.isError && inner == Self.password, Self.short(framed))
    }

    private func keepsShownPasswordAway() async {
        _ = await fill("Password", on: "/reveal", submit: false)
        _ = await value("document.getElementById('show').click()")
        let type = await value("pass.type"), words = await call(AgentToolCatalog.snapshot).text
        report("vault: a shown password stays out of the snapshot", type == "text" && !words.contains(Self.password), type)
    }

    private func guardsAddresses() async {
        for button in ["Carry it", "Open a window with it", "Load a frame with it"] {
            _ = await fill("Password", on: "/carry", submit: false)
            let before = await landings()
            let clicked = await press(button)
            try? await Task.sleep(for: .seconds(1))
            let after = await landings(), words = await call(AgentToolCatalog.snapshot).text
            let said = clicked.text + words
            report("vault: “\(button)” does not leave with the password", before == after && !said.contains(Self.password),
                   "\(before) then \(after) requests")
        }
        _ = await fill("Password", on: "/carry", submit: false)
        let before = await landings()
        _ = await press("Carry nothing")
        let went = await waits { await self.landings() == before + 1 }
        report("vault: an address without the password still opens", went, "")
    }

    private func fillsCodes() async {
        for (page, name) in [("/code", "Verification code"), ("/boxes", "Digit 1")] {
            let filled = await fill(name, on: page, submit: true, kind: "one_time_code")
            let arrived = await waits { await self.value("location.pathname") == "/home" }
            let digits = await received().values.joined()
            report("vault: a code goes into \(page)", !filled.isError && arrived && digits.count == 6
                   && digits.allSatisfy(\.isNumber) && !filled.text.contains(digits), Self.short(filled))
        }
    }

    private func makesPasswords() async {
        let words = await open("/sign-up")
        _ = await call(AgentToolCatalog.type, ["ref": reference("Email", in: words), "text": .string("new@example.test")])
        let made = await call(VaultToolCatalog.fillCredential, ["ref": reference("New password", in: words),
                                                                "kind": .string("new_password"), "submit": .bool(false)])
        let first = await value("pass.value"), second = await value("again.value")
        let saved = vault.items.first { $0.username == "new@example.test" }
        var kept: String?
        if let saved { kept = await vault.secret(of: saved.id)?.password }
        report("vault: a made password goes into both fields and an item", !made.isError && first.count >= 12 && first == second
               && kept == first && !made.text.contains(first), Self.short(made))
        if let saved { try? await vault.delete(saved.id) }
    }

    private func refusesOtherSites() async {
        let framed = await fill("Password", on: "/framed-other", submit: false, item: "QA sign-in")
        report("vault: a frame from another site gets nothing", framed.isError, Self.short(framed))
        let away = await call(AgentToolCatalog.navigate, ["url": .string(other + "/sign-in")])
        let words = await call(AgentToolCatalog.snapshot).text
        let refused = await call(VaultToolCatalog.fillCredential, ["ref": reference("Password", in: words),
                                                                   "item": .string("QA sign-in")])
        let left = await value("pass.value")
        report("vault: another address of this computer gets nothing", !away.isError && refused.isError && left.isEmpty,
               Self.short(refused))
    }

    private func marksTypedPasswords() async {
        _ = await open("/sign-in")
        guard let tab = client.tab(forSession: session) else { return report("vault: a tab", false, "") }
        let binding = BrowserVaultTypingWitness()
        tab.devTools.onVaultBinding = { params, _ in binding.heard(params) }
        await VaultPageScripts.installWatch(tab.devTools)
        _ = await value("pass.focus()")
        _ = try? await tab.devTools.send("Input.insertText", ["text": .string("typed-not-real")], timeout: .seconds(10))
        let told = await waits { binding.kinds.contains("typedSecret") }
        await VaultPageScripts.noteSecretsShown([], on: tab.devTools, fills: tab.vaultFills)
        let script = await call(AgentToolCatalog.evaluate, ["function": .string("() => document.getElementById('pass').value")])
        let shot = await call(AgentToolCatalog.screenshot)
        report("vault: the page tells of a typed password", told, "\(binding.kinds)")
        report("vault: a typed password is kept from scripts and pictures", script.isError && shot.isError,
               "\(Self.short(script)) / \(Self.short(shot))")
        tab.devTools.onVaultBinding = nil
    }

    private var other: String { base.replacingOccurrences(of: "127.0.0.1", with: "localhost") }

    private func open(_ path: String) async -> String {
        _ = await call(AgentToolCatalog.navigate, ["url": .string(base + path)])
        var words = await call(AgentToolCatalog.snapshot).text
        for _ in 0..<20 where !words.contains("textbox") {
            try? await Task.sleep(for: .milliseconds(150))
            words = await call(AgentToolCatalog.snapshot).text
        }
        return words
    }

    private func fill(_ field: String, on path: String, submit: Bool, kind: String = "login", item: String? = nil) async
        -> AgentToolResult {
        let words = await open(path)
        var arguments: [String: JSONValue] = ["ref": reference(field, in: words), "submit": .bool(submit), "kind": .string(kind)]
        if let item { arguments["item"] = .string(item) }
        return await call(VaultToolCatalog.fillCredential, arguments)
    }

    private func press(_ name: String) async -> AgentToolResult {
        let words = await call(AgentToolCatalog.snapshot).text
        return await call(AgentToolCatalog.click, ["ref": reference("button \"\(name)", in: words)])
    }

    private func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> AgentToolResult {
        await tools.run(tool: tool, arguments: .object(arguments), sessionID: session)
    }

    private func value(_ expression: String) async -> String {
        let answer = try? await client.tab(forSession: session)?.devTools.send("Runtime.evaluate", [
            "expression": .string("Promise.resolve(\(expression)).then(String)"), "awaitPromise": .bool(true), "returnByValue": .bool(true)
        ], timeout: .seconds(10))
        return answer?["result"]?["value"]?.stringValue ?? ""
    }

    private func received() async -> [String: String] {
        let text = await value("fetch('/received').then(answer => answer.text())")
        return (try? JSONDecoder().decode([String: String].self, from: Data(text.utf8))) ?? [:]
    }

    private func landings() async -> Int { Int(await value("fetch('/count').then(answer => answer.text())")) ?? -1 }

    private func waits(_ until: @MainActor () async -> Bool) async -> Bool {
        for _ in 0..<40 {
            if await until() { return true }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return false
    }

    private func reference(_ words: String, in snapshot: String) -> JSONValue {
        let line = snapshot.split(separator: "\n").first { $0.contains(words) && $0.contains("[ref=") }
        return .string(line?.components(separatedBy: "[ref=").last?.components(separatedBy: "]").first ?? "none")
    }

    private static func short(_ result: AgentToolResult) -> String {
        String(result.text.replacingOccurrences(of: "\n", with: " ").prefix(160))
    }
}

@MainActor
private final class BrowserVaultTypingWitness {
    private(set) var kinds: [String] = []

    func heard(_ params: JSONValue) {
        guard let payload = params["payload"]?.stringValue,
              let fields = try? JSONDecoder().decode([String: String].self, from: Data(payload.utf8)) else { return }
        kinds.append(fields["kind"] ?? "sign-in")
    }
}
