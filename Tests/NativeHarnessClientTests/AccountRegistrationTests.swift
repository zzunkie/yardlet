import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor final class AccountRegistrationTests: XCTestCase {
    func testCodexChecksTheActiveWorkspaceBeforeAnyQuotaRequestAndKeepsBindings() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func home(_ name: String, user: String = "user", workspace: String) throws -> URL {
            let home = root.appending(path: name)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let result = ["sessions": [["isActive": true, "userId": user, "selectedWorkspaceAccountId": workspace]]]
            try JSONSerialization.data(withJSONObject: result).write(to: home.appending(path: "registration"))
            return home
        }
        let native = try home(".codex", workspace: "personal")
        let copied = try home("copied", workspace: "personal")
        let team = try home("work", workspace: "team")
        let second = try home("second", workspace: "team")
        let colleague = try home("colleague", user: "another-user", workspace: "team")
        let history = copied.appending(path: "saved-session")
        try Data("original conversation".utf8).write(to: history)
        let cli = root.appending(path: "codex")
        try Data(#"""
        #!/usr/bin/env python3
        import json, os, sys
        from pathlib import Path
        home = Path(os.environ["CODEX_HOME"])
        if not (home / "registration").is_file(): sys.exit(1)
        for line in sys.stdin:
            request = json.loads(line)
            method = request.get("method")
            if "id" not in request: continue
            with (home / "calls").open("a") as f: print(method, file=f)
            if method == "accountSession/list":
                assert request["params"]["refreshWorkspaceMetadata"] is False
                result = json.loads((home / "registration").read_text())
            elif method == "account/read":
                result = {"account":{"type":"chatgpt","email":"owner@example.test","planType":"team"}}
            else: result = {}
            print(json.dumps({"id":request["id"],"result":result}), flush=True)
        """#.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.nativePath)
        let runtime = RuntimeSelectionStore(discoversRuntimes: false, loadsPersistedSelections: false)
        runtime.select(cli, for: .codex)
        let records = root.appending(path: "connections.json")
        let first = ProviderConnectionStore(fileURL: records)
        let alias = try first.add(name: "Copy", harness: .codex, home: copied)
        let work = try first.add(name: "Team", harness: .codex, home: team)
        let workAlias = try first.add(name: "Second", harness: .codex, home: second)
        let other = try first.add(name: "Colleague", harness: .codex, home: colleague)
        let original = try Data(contentsOf: records)
        let store = ProviderConnectionStore(fileURL: records)
        store.codexEnvironmentManager = CodexEnvironmentManager(paths: .init(nativeHomeURL: native, yardletRootURL: root))
        store.selection[.codex] = alias.id
        store.setInAutomaticAssignment(true, for: store.choice(for: .codex, connection: alias))
        await store.check(defaultsOf: [.codex], savedOf: [.codex], policy: .refresh, runtimeSelections: runtime)
        XCTAssertEqual(store.duplicateOwners, [alias.id: "native:codex", workAlias.id: work.id])
        XCTAssertEqual(store.choices(for: [.codex]).map(\.id), ["native:codex", work.id, other.id])
        XCTAssertEqual(AccountGroupProjection.groups(from: store.choices(for: [.codex], includingMoving: true)).count, 3)
        let duplicate = store.choice(for: .codex, connection: alias)
        XCTAssertFalse(duplicate.canSelect)
        XCTAssertFalse(store.isInAutomaticAssignment(duplicate))
        XCTAssertNil(store.selected(for: .codex))
        store.choose(duplicate)
        XCTAssertNil(store.selected(for: .codex))
        XCTAssertEqual(store.startConnection(workAlias), work)
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()), runtimeSelections: runtime, connections: store)
        XCTAssertFalse(model.automaticAssignmentCandidates(harness: .codex, model: nil).contains { $0.choice.id == alias.id })
        XCTAssertFalse(store.offersAutomaticNewTaskAccount(for: .codex))
        XCTAssertNil(store.startConnection(alias))
        await store.check(defaultsOf: [.codex], savedOf: [.codex], policy: .ifStale, runtimeSelections: runtime)
        for folder in [copied, second] {
            let calls = try String(contentsOf: folder.appending(path: "calls"), encoding: .utf8)
            XCTAssertEqual(calls.split(separator: "\n"), ["initialize", "accountSession/list"])
        }
        for folder in [native, team, colleague] {
            let calls = try String(contentsOf: folder.appending(path: "calls"), encoding: .utf8)
            XCTAssertTrue(calls.contains("account/rateLimits/read"))
        }
        let remote = AppModelRemoteBridge.remoteHostAccount(duplicate, store: store)
        let peer = ProviderConnectionStore()
        let decoded = try JSONDecoder().decode(RemoteAccount.self, from: JSONEncoder().encode(remote))
        peer.applyRemoteAccounts([decoded], picksNewTaskAccount: true)
        let projection = try XCTUnwrap(peer.choices(for: [.codex], includingMoving: true).first { $0.id == alias.id })
        XCTAssertFalse(projection.canSelect)
        XCTAssertEqual(projection.duplicateOf, "native:codex")
        let older = try JSONDecoder().decode(RemoteAccount.self, from: Data(#"{"id":"old","name":"Work","usage":[],"harness":"codex","connectionName":"Work"}"#.utf8))
        peer.applyRemoteAccounts([older], picksNewTaskAccount: true)
        XCTAssertNil(peer.choice(for: .codex, connection: peer.connections.first).duplicateOf)
        XCTAssertEqual(try Data(contentsOf: records), original)
        try store.remove(alias)
        XCTAssertEqual(try String(contentsOf: history, encoding: .utf8), "original conversation")
    }

    func testRemovingPrimaryPromotesAndChecksExactlyOneOfItsTwoAliases() async throws {
        let polls = AccountRegistrationPolls()
        let store = ProviderConnectionStore(connectionLoader: { connection, _ in
            await polls.record(connection.id)
            return HarnessAccountSnapshot(id: connection.id, harness: .codex, providerID: nil, state: .signedIn,
                accountLabel: "person@example.test", detail: "", credentialOwner: "Codex", checkedAt: Date(),
                usage: [], canLogin: false, canLogout: true)
        })
        store.registrationLoader = { _, connection, _ in
            connection == nil ? .independent : .principal(user: "user", workspace: "work")
        }
        func add(_ id: String) throws -> ProviderConnection {
            let slot = ProviderConnection(id: id, name: id, harness: .codex, providerID: nil,
                                          homePath: "/" + id, credentialSelector: nil)
            try store.save(slot)
            return slot
        }
        let primary = try add("primary"), first = try add("first"), second = try add("second")
        let runtime = RuntimeSelectionStore(discoversRuntimes: false, loadsPersistedSelections: false)
        await store.check(defaultsOf: [], savedOf: [.codex], runtimeSelections: runtime)
        XCTAssertNil(store.snapshots[first.id])
        XCTAssertNil(store.snapshots[second.id])
        XCTAssertEqual(store.duplicateOwners, [first.id: primary.id, second.id: primary.id])
        store.selection[.codex] = primary.id
        var atRemoval: [String: String]?
        store.onRemove = { [weak store] _ in atRemoval = store?.duplicateOwners }
        try await store.remove(primary, runtimeSelections: runtime)
        XCTAssertEqual(atRemoval, [second.id: first.id])
        XCTAssertEqual(store.duplicateOwners, [second.id: first.id])
        XCTAssertEqual(store.selected(for: .codex), first)
        XCTAssertEqual(store.readingStatus[first.id], .current)
        XCTAssertEqual(store.snapshots[first.id]?.state, .signedIn)
        XCTAssertFalse(store.choice(for: .codex, connection: second).canSelect)
        let calls = await polls.ids
        XCTAssertEqual(calls, [primary.id, first.id])
    }

    func testMalformedRemoteOwnersCannotRedirectTheSelection() {
        func row(_ id: String, owner: String?, harness: String = "codex") -> RemoteAccount {
            var row = RemoteAccount(id: id, name: id)
            row.harness = harness
            row.connectionName = id
            row.duplicateOf = owner
            return row
        }
        let store = ProviderConnectionStore()
        store.applyRemoteAccounts([row("self", owner: "self"), row("one", owner: "two"), row("two", owner: "one"),
            row("cross", owner: "different"), row("different", owner: nil, harness: "claude-code"),
            row("dangling", owner: "missing"), row("valid", owner: "native:codex")], picksNewTaskAccount: false)
        XCTAssertEqual(store.duplicateOwners, ["valid": "native:codex"])
        for id in ["self", "one", "two", "cross", "dangling"] {
            store.selection[.codex] = id
            XCTAssertEqual(store.selection[.codex], id)
        }
        store.selection[.codex] = "valid"
        XCTAssertNil(store.selection[.codex])
    }

    func testStoreAliasesRespectProviderAndConfiguration() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(#"{"defaultProvider":"anthropic"}"#.utf8).write(to: root.appending(path: "settings.json"))
        for (harness, variable) in [(HarnessKind.hermes, "HERMES_HOME"), (.kimiCode, "KIMI_CODE_HOME"),
                                    (.grokBuild, "GROK_HOME"), (.pi, "PI_CODING_AGENT_DIR"), (.openCode, "XDG_DATA_HOME")] {
            let saved = ProviderConnection(id: "saved", name: "Work", harness: harness, providerID: nil,
                                           homePath: root.nativePath, credentialSelector: nil)
            let env = saved.environment
            let native = AccountRegistration.folder(harness: harness, connection: nil, home: root, environment: env)
            let binding = AccountRegistration.folder(harness: harness, connection: saved, home: root, environment: env)
            XCTAssertEqual(AccountRegistration.owners([("native", native), ("saved", binding)]), ["saved": "native"])
            var elsewhere = env
            elsewhere[variable] = root.appending(path: "different").nativePath
            XCTAssertNotEqual(AccountRegistration.folder(harness: harness, connection: nil, home: root, environment: elsewhere), binding)
            if harness == .openCode {
                let relative = AccountRegistration.folder(harness: harness, connection: nil, home: root,
                                                         environment: [variable: "relative"])
                XCTAssertEqual(relative, AccountRegistration.folder(harness: harness, connection: nil, home: root, environment: [:]))
            }
            if harness == .pi {
                let other = ProviderConnection(id: "other", name: "Other", harness: .pi, providerID: "openai",
                                               homePath: root.nativePath, credentialSelector: nil)
                XCTAssertNotEqual(AccountRegistration.folder(harness: .pi, connection: other, home: root, environment: env), binding)
            }
        }
    }

    func testClaudeLoginCompletionKeepsDifferentOrganizationsAndReleasesAChangedSlot() async throws {
        let personal = "native:claude-code"
        let polls = AccountRegistrationPolls()
        let store = ProviderConnectionStore(defaultLoader: { descriptor, _ in
            await polls.record(personal)
            return .unavailable(for: descriptor)
        }, connectionLoader: { connection, _ in
            await polls.record(connection.id)
            return .unavailable(for: HarnessCatalog.descriptor(for: .claudeCode)!)
        })
        let first = ProviderConnection(id: "one", name: "Team", harness: .claudeCode,
            providerID: nil, homePath: "/one", credentialSelector: nil)
        let second = ProviderConnection(id: "two", name: "Copy", harness: .claudeCode,
            providerID: nil, homePath: "/two", credentialSelector: nil)
        try store.save(first)
        try store.save(second)
        let runtime = RuntimeSelectionStore(discoversRuntimes: false, loadsPersistedSelections: false)
        func loader(_ secondOrg: String) -> AccountRegistration.Loader {
            { _, connection, _ in
                let org = connection == nil ? "personal" : connection?.id == second.id ? secondOrg : "team"
                return .claude(.object(["authMethod": .string("claude.ai"), "loggedIn": .bool(true),
                    "email": .string("person@example.test"), "orgName": .string("org"), "orgId": .string(org)]))
            }
        }
        store.registrationLoader = loader("team")
        store.selection[.claudeCode] = second.id
        await store.check(defaultsOf: [.claudeCode], savedOf: [.claudeCode], policy: .restart, runtimeSelections: runtime)
        XCTAssertEqual(store.selection[.claudeCode], first.id)
        XCTAssertEqual(store.duplicateOwners, [second.id: first.id])
        let checked = await polls.ids
        XCTAssertEqual(checked.sorted(), [first.id, personal].sorted())
        store.registrationLoader = loader("different-team")
        await store.check(store.choice(for: .claudeCode, connection: second), policy: .restart, runtimeSelections: runtime)
        XCTAssertTrue(store.duplicateOwners.isEmpty)
        let rechecked = await polls.ids
        XCTAssertEqual(rechecked.last, second.id)
    }

    func testOrganizationIdentityAndSingleKeyringRegistrations() async throws {
        func claude(_ org: String?) -> AccountRegistration {
            var fields: [String: JSONValue] = ["loggedIn": .bool(true), "authMethod": .string("claude.ai"),
                "email": .string("owner@example.test"), "orgName": .string("Same display name")]
            fields["orgId"] = org.map(JSONValue.string)
            return .claude(.object(fields))
        }
        let rows: [(String, AccountRegistration)] = [("personal", claude("personal")), ("team", claude("work")),
            ("copy", claude("work")), ("unknown", claude(nil)), ("also unknown", claude(nil))]
        XCTAssertEqual(AccountRegistration.owners(rows), ["copy": "team"])
        let store = ProviderConnectionStore()
        let saved = ProviderConnection(id: "legacy", name: "Saved", harness: .antigravityCLI, providerID: nil,
                                       homePath: nil, credentialSelector: nil)
        try store.save(saved)
        await store.inspectRegistrations(for: .antigravityCLI, runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false))
        XCTAssertEqual(store.duplicateOwners[saved.id], AccountChoice.nativeID(for: .antigravityCLI))
        XCTAssertFalse(store.choice(for: .antigravityCLI, connection: saved).canSelect)
    }
}


private actor AccountRegistrationPolls {
    private(set) var ids: [String] = []
    func record(_ id: String) { ids.append(id) }
}
