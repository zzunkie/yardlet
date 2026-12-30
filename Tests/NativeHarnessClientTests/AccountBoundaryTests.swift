import Foundation
import Security
import XCTest
@testable import NativeHarnessClient

@MainActor
final class AccountBoundaryTests: XCTestCase {
    func testSignedOutCodexAccountDoesNotRequireAuthenticatedUsageReads() {
        let account: JSONValue = .object(["account": .null])

        XCTAssertFalse(HarnessAccountBroker.codexAccountIsSignedIn(account))

        let snapshot = HarnessAccountBroker.codexSnapshot(
            account: account,
            rateLimits: nil,
            accountUsage: nil
        )
        XCTAssertEqual(snapshot.state, .signedOut)
        XCTAssertTrue(snapshot.canLogin)
        XCTAssertFalse(snapshot.canLogout)

        let ownProvider = HarnessAccountBroker.codexSnapshot(
            account: .object(["account": .null, "requiresOpenaiAuth": .bool(false)]),
            rateLimits: nil,
            accountUsage: nil
        )
        XCTAssertEqual(ownProvider.state, .unknown)
        XCTAssertFalse(ownProvider.canLogin)
    }

    func testCodexTokenExpiredErrorDetection() {
        let expired = CodexRPCRequestFailure(
            requestID: 3,
            payload: .object(["message": .string(
                "Failed to refresh token: Your access token could not be refreshed. Please log out and sign in again."
            )])
        )
        XCTAssertTrue(HarnessAccountBroker.isTokenExpiredError(expired))

        let cachedExpired = CodexRPCRequestFailure(
            requestID: 3,
            payload: .object(["message": .string("cached Login token is expired and cannot be refreshed")])
        )
        XCTAssertTrue(HarnessAccountBroker.isTokenExpiredError(cachedExpired))

        let transient = CodexRPCRequestFailure(
            requestID: 3,
            payload: .object(["message": .string("upstream timeout")])
        )
        XCTAssertFalse(HarnessAccountBroker.isTokenExpiredError(transient))

        let network = CodexRPCRequestFailure(
            requestID: 3,
            payload: .object(["message": .string("connect ECONNREFUSED 127.0.0.1:443")])
        )
        XCTAssertFalse(HarnessAccountBroker.isTokenExpiredError(network))

        let noMessage = CodexRPCRequestFailure(
            requestID: 3,
            payload: .object(["code": .integer(-32000)])
        )
        XCTAssertFalse(HarnessAccountBroker.isTokenExpiredError(noMessage))

        let wrappedTransient = CodexRPCRequestFailure(
            requestID: 3,
            payload: .object(["message": .string("Failed to refresh token: upstream timeout")])
        )
        XCTAssertFalse(HarnessAccountBroker.isTokenExpiredError(wrappedTransient))

        let wrappedCachedTransient = CodexRPCRequestFailure(
            requestID: 3,
            payload: .object(["message": .string("failed to refresh cached Login token: connect ECONNREFUSED")])
        )
        XCTAssertFalse(HarnessAccountBroker.isTokenExpiredError(wrappedCachedTransient))

        let inData = CodexRPCRequestFailure(
            requestID: 3,
            payload: .object([
                "message": .string("token refresh failed"),
                "data": .string("Your access token could not be refreshed")
            ])
        )
        XCTAssertTrue(HarnessAccountBroker.isTokenExpiredError(inData))

        let nestedData = CodexRPCRequestFailure(
            requestID: 3,
            payload: .object([
                "message": .string("token refresh failed"),
                "data": .object(["detail": .string("cached Login token is expired")])
            ])
        )
        XCTAssertTrue(HarnessAccountBroker.isTokenExpiredError(nestedData))

        let exitedExpired = HarnessAdapterError.processExited(
            code: 1,
            message: "Your access token could not be refreshed. Please log out and sign in again."
        )
        XCTAssertTrue(HarnessAccountBroker.isTokenExpiredError(exitedExpired))

        let exitedTransient = HarnessAdapterError.processExited(
            code: 1, message: "upstream timeout"
        )
        XCTAssertFalse(HarnessAccountBroker.isTokenExpiredError(exitedTransient))
    }

    func testCodexExpiredTokenProducesSignedOutSnapshotThroughBroker() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-codex-expired-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appending(path: "codex")
        try Data("""
        #!/bin/sh
        while IFS= read -r line; do
          id=$(echo "$line" | /usr/bin/python3 -c "import sys,json; print(json.loads(sys.stdin.read()).get('id',''))" 2>/dev/null || echo "")
          method=$(echo "$line" | /usr/bin/python3 -c "import sys,json; print(json.loads(sys.stdin.read()).get('method',''))" 2>/dev/null || echo "")
          case "$method" in
            initialize)
              printf '{"id":%s,"result":{}}\\n' "$id"
              ;;
            account/read)
              printf '{"id":%s,"result":{"account":{"email":"owner@example.test","planType":"pro"}}}\\n' "$id"
              ;;
            account/rateLimits/read)
              printf '{"id":%s,"error":{"code":-32000,"message":"Failed to refresh token: Your access token could not be refreshed. Please log out and sign in again."}}\\n' "$id"
              ;;
            *)
              printf '{"id":%s,"result":{}}\\n' "$id"
              ;;
          esac
        done
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .codex))
        let snapshot = await HarnessAccountBroker().snapshot(for: descriptor, executableURL: executable)
        XCTAssertEqual(snapshot.state, .signedOut)
        XCTAssertEqual(snapshot.accountLabel, "owner@example.test", "The email from account/read is preserved")
        XCTAssertEqual(snapshot.lastAccount?.label, "owner@example.test", "lastAccount carries the email for the UI")
        XCTAssertEqual(snapshot.providerID, "openai-codex")
        XCTAssertTrue(snapshot.canLogin)
        XCTAssertFalse(snapshot.canLogout)
        XCTAssertFalse(snapshot.usage.isEmpty, "Not-exposed usage metric is included")
    }

    func testCodexTransientErrorKeepsSignedInSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-codex-transient-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appending(path: "codex")
        try Data("""
        #!/bin/sh
        while IFS= read -r line; do
          id=$(echo "$line" | /usr/bin/python3 -c "import sys,json; print(json.loads(sys.stdin.read()).get('id',''))" 2>/dev/null || echo "")
          method=$(echo "$line" | /usr/bin/python3 -c "import sys,json; print(json.loads(sys.stdin.read()).get('method',''))" 2>/dev/null || echo "")
          case "$method" in
            initialize)
              printf '{"id":%s,"result":{}}\\n' "$id"
              ;;
            account/read)
              printf '{"id":%s,"result":{"account":{"email":"owner@example.test","planType":"pro"}}}\\n' "$id"
              ;;
            account/rateLimits/read)
              printf '{"id":%s,"error":{"code":-32000,"message":"upstream timeout"}}\\n' "$id"
              ;;
            account/usage/read)
              printf '{"id":%s,"error":{"code":-32000,"message":"upstream timeout"}}\\n' "$id"
              ;;
            *)
              printf '{"id":%s,"result":{}}\\n' "$id"
              ;;
          esac
        done
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .codex))
        let snapshot = await HarnessAccountBroker().snapshot(for: descriptor, executableURL: executable)
        XCTAssertEqual(snapshot.state, .signedIn)
        XCTAssertEqual(snapshot.accountLabel, "owner@example.test")
    }

    func testPiAccountCheckDoesNotRequestCredentialMaterial() async {
        let broker = HarnessAccountBroker()
        let command = await broker.loginCommand(
            for: .pi,
            executableURL: URL(filePath: "/tmp/pi")
        )
        XCTAssertEqual(command?.initialInput, "/login\r")
        XCTAssertFalse(command?.arguments.contains("--credentials") ?? true)
    }

    func testOpenCodeConnectPreservesProviderPicker() async {
        let broker = HarnessAccountBroker()
        let command = await broker.loginCommand(
            for: .openCode,
            executableURL: URL(filePath: "/tmp/opencode")
        )

        XCTAssertEqual(command?.arguments, ["auth", "login"])
        XCTAssertEqual(command?.interaction, .terminalRequired)
        XCTAssertNil(command?.initialInput)
    }

    func testOpenCodeLogoutOpensItsCredentialSelector() async {
        let command = await HarnessAccountBroker().logoutCommand(for: .openCode, executableURL: URL(filePath: "/tmp/opencode"))
        XCTAssertEqual(command?.arguments, ["auth", "logout"])
        XCTAssertEqual(command?.interaction, .terminalRequired)
    }

    func testAccountCommandsDisableTheirHarnessUpdater() async {
        let broker = HarnessAccountBroker()
        let executable = URL(filePath: "/tmp/test-cli")
        for (harness, flag) in [(HarnessKind.claudeCode, "DISABLE_AUTOUPDATER"), (.museCode, "MUSE_NO_AUTO_UPDATE")] {
            let login = await broker.loginCommand(for: harness, executableURL: executable)
            let logout = await broker.logoutCommand(for: harness, executableURL: executable)
            XCTAssertEqual(login?.environment[flag], "1")
            XCTAssertEqual(logout?.environment[flag], "1")
        }
    }

    func testClaudeSignInAgainFillsInTheAccountsAddress() async {
        let broker = HarnessAccountBroker()
        let executable = URL(filePath: "/tmp/claude")
        let renew = await broker.loginCommand(for: .claudeCode, executableURL: executable, email: " owner@example.test ")
        XCTAssertEqual(renew?.arguments, ["auth", "login", "--email", "owner@example.test"])
        for unsafe in ["-owner@example.test", "owner@example.test --console", "Owner", "", nil] {
            let login = await broker.loginCommand(for: .claudeCode, executableURL: executable, email: unsafe)
            XCTAssertEqual(login?.arguments, ["auth", "login"], unsafe ?? "nil")
        }
        let cursor = await broker.loginCommand(for: .cursorAgent, executableURL: executable, email: "owner@example.test")
        XCTAssertEqual(cursor?.arguments, ["login"], "Other harnesses' sign-ins take no address")
    }

    func testCursorStatusNamesOnlyTheReportedEmail() {
        XCTAssertEqual(HarnessAccountBroker.cursorAccountEmail(from: #"{"status":"authenticated","email":"owner@example.test"}"#),
                       "owner@example.test")
        XCTAssertNil(HarnessAccountBroker.cursorAccountEmail(from: #"{"status":"authenticated","message":"owner@example.test"}"#))
        XCTAssertEqual(HarnessAccountBroker.cursorAccountEmail(
            from: #"{"status":"authenticated","isAuthenticated":true,"userInfo":{"email":"owner@example.test","userId":1}}"#),
            "owner@example.test")
        XCTAssertEqual(HarnessAccountBroker.cursorAccountEmail(
            from: #"{"email":"","userInfo":{"email":"owner@example.test"}}"#), "owner@example.test")
    }

    func testAntigravityLoginUsesOfficialAgyAndExplainsQuietBrowserHandoff() async throws {
        let broker = HarnessAccountBroker()
        let command = await broker.loginCommand(
            for: .antigravityCLI,
            executableURL: URL(filePath: "/usr/bin/false")
        )

        XCTAssertEqual(command?.arguments, [])
        XCTAssertEqual(command?.initialInput, "\r")
        XCTAssertEqual(command?.initialInputTrigger, "Select login method:")
        XCTAssertEqual(command?.interaction, .guided)
        XCTAssertTrue(command?.startupMessage?.contains("Antigravity") ?? false)
        XCTAssertEqual(command?.environment["AGY_CLI_DISABLE_AUTO_UPDATE"], "true")
        let executable = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: executable) }
        try Data("""
        #!/bin/sh
        [ "$*" = "help acp" ] && [ "$AGY_CLI_DISABLE_AUTO_UPDATE" = true ] || exit 1
        echo '  --login    Sign in'
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let dedicated = await broker.loginCommand(
            for: .antigravityCLI,
            executableURL: executable
        )
        XCTAssertEqual(dedicated?.arguments, ["acp", "--login"])
        XCTAssertNil(dedicated?.initialInput)
        XCTAssertNil(dedicated?.initialInputTrigger)
        let controller = AccountLoginController()
        controller.start(try XCTUnwrap(dedicated))
        XCTAssertEqual(controller.phase, .browserHandoff)
        controller.stop()
        let logout = await broker.logoutCommand(for: .antigravityCLI, executableURL: executable)
        XCTAssertEqual(logout?.environment["AGY_CLI_DISABLE_AUTO_UPDATE"], "true")
        XCTAssertNotNil(logout?.initialInputTrigger)
    }

    func testChangingRuntimeDuringLoginDiscoveryDoesNotOpenTheOldConsole() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cli = root.appending(path: "agy")
        try Data("""
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        touch checking
        while [ ! -f release ]; do sleep 0.02; done
        echo '  --login    Sign in'
        """.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .antigravityCLI))
        let model = AccountCenterModel(connections: ProviderConnectionStore())
        let runtime = RuntimeSelectionStore(defaults: SuggestionVolatileDefaults(), discoversRuntimes: false,
                                            loadsPersistedSelections: false)
        runtime.select(cli, for: descriptor.id)
        let login = Task { await model.login(descriptor: descriptor, runtimeSelections: runtime) }
        try await waitUntil { FileManager.default.fileExists(atPath: root.appending(path: "checking").path) }
        runtime.select(URL(filePath: "/usr/bin/true"), for: descriptor.id)
        try Data().write(to: root.appending(path: "release"))
        await login.value
        XCTAssertNil(model.activeHarness)
        XCTAssertFalse(model.loginController.isRunning)
    }

    func testOpenCodeProviderStateRequiresStoredConnectionInsteadOfInheritedEnvironmentKey() {
        let environmentBackedProvider = """
        Credentials ~/.local/share/opencode/auth.json
        0 credentials

        Environment
        Google GEMINI_API_KEY
        1 environment variable
        """
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .openCode,
                result: AccountCommandResult(exitCode: 0, output: environmentBackedProvider)
            ),
            .signedOut
        )
        XCTAssertEqual(
            HarnessAccountBroker.openCodeProviderEvidence(from: environmentBackedProvider.lowercased()),
            HarnessAccountBroker.OpenCodeProviderEvidence(
                persistedCredentialCount: 0,
                environmentVariableCount: 1
            )
        )
        XCTAssertEqual(
            HarnessAccountBroker.openCodePersistedCredentialCount(
                from: environmentBackedProvider.lowercased()
            ),
            0
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .openCode,
                result: AccountCommandResult(
                    exitCode: 0,
                    output: "0 credentials\n0 environment variables\n"
                )
            ),
            .signedOut
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .openCode,
                result: AccountCommandResult(
                    exitCode: 0,
                    output: "1 credential\n0 environment variables\n"
                )
            ),
            .signedIn
        )
    }

    func testOpenCodeTwoIntegrationTableCountsStoredAndEnvironmentRows() async throws {
        let cases: [(String, HarnessAccountBroker.OpenCodeProviderEvidence?, AccountAuthState)] = [
            ("No authenticated integrations\n", .init(persistedCredentialCount: 0, environmentVariableCount: 0), .signedOut),
            ("OpenAI  OAuth                       stored\n", .init(persistedCredentialCount: 1, environmentVariableCount: 0), .signedIn),
            ("Anthropic  ANTHROPIC_API_KEY           environment\n",
             .init(persistedCredentialCount: 0, environmentVariableCount: 1), .signedOut),
            ("GitHub Copilot  OAuth  stored\nAnthropic  ANTHROPIC_API_KEY  environment\n",
             .init(persistedCredentialCount: 1, environmentVariableCount: 1), .signedIn),
            ("OpenAI  OAuth  expired-ish\n", nil, .unknown)
        ]
        for (output, evidence, state) in cases {
            XCTAssertEqual(HarnessAccountBroker.openCodeProviderEvidence(from: output.lowercased()), evidence, output)
            XCTAssertEqual(HarnessAccountBroker.commandAccountState(
                for: .openCode, result: AccountCommandResult(exitCode: 0, output: output)), state, output)
        }

        XCTAssertTrue(HarnessAccountBroker.openCodeOffersStandalone(helpOutput:
            "GLOBAL FLAGS\n  --standalone        Run with a private server instead of the background service\n"))
        XCTAssertFalse(HarnessAccountBroker.openCodeOffersStandalone(helpOutput: "  --print-logs  (server logs require --standalone)\n"))
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let program = root.appending(path: "opencode")
        try "#!/bin/sh\nif [ \"$2\" = list ]; then echo 'OpenAI  OAuth  stored'; else echo '  --standalone  Run with a private server'; fi\n"
            .write(to: program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path(percentEncoded: false))
        let isolated = HarnessAccountBroker(connection: ProviderConnection(id: "o", name: "O", harness: .openCode,
            providerID: nil, homePath: root.path(percentEncoded: false), credentialSelector: nil))
        let login = await isolated.loginCommand(for: .openCode, executableURL: program)
        let logout = await isolated.logoutCommand(for: .openCode, executableURL: program)
        XCTAssertEqual(login?.arguments, ["auth", "login", "--standalone"])
        XCTAssertEqual(logout?.arguments, ["auth", "logout", "--standalone"])
        let listed = await isolated.snapshot(for: try XCTUnwrap(HarnessCatalog.descriptor(for: .openCode)), executableURL: program)
        XCTAssertEqual(listed.state, .signedIn)
        XCTAssertTrue(listed.canLogout)
        let shared = await HarnessAccountBroker().loginCommand(for: .openCode, executableURL: program)
        XCTAssertEqual(shared?.arguments, ["auth", "login"], "The default home keeps OpenCode's own background service")
    }

    func testOpenCodeProviderEvidenceReadsDecoratedCountFooterInsteadOfCredentialsHeading() {
        for count in [0, 1, 12] {
            let output = """
            \u{1B}[0m
            ┌  Credentials \u{1B}[90m/Users/person2026/.local/share/opencode/auth.json
            │
            └  \(count) credentials

            ┌  Environment
            │
            ●  Google \u{1B}[90mGEMINI_API_KEY
            │
            └  1 environment variable
            """
            let normalized = AccountLoginController.stripANSI(output).lowercased()
            XCTAssertEqual(
                HarnessAccountBroker.openCodeProviderEvidence(from: normalized),
                .init(persistedCredentialCount: count, environmentVariableCount: 1)
            )
            XCTAssertEqual(
                HarnessAccountBroker.commandAccountState(
                    for: .openCode,
                    result: AccountCommandResult(exitCode: 0, output: output)
                ),
                count > 0 ? .signedIn : .signedOut
            )
        }
    }

    func testOpenCodeProviderEvidenceDoesNotInferCountFromHeadingOrUnrelatedNumbers() {
        for output in [
            "┌  Credentials /Users/person2026/.local/share/opencode/auth.json",
            "OpenCode 1.18.18\nWarning: failed to read 2 credentials",
            "●  Provider 3 credentials oauth",
            "└  1 credentials unavailable"
        ] {
            XCTAssertNil(HarnessAccountBroker.openCodeProviderEvidence(from: output.lowercased()))
            XCTAssertEqual(
                HarnessAccountBroker.commandAccountState(
                    for: .openCode,
                    result: AccountCommandResult(exitCode: 0, output: output)
                ),
                .unknown
            )
        }
    }

    func testOpenCodeDecoratedAuthListPublishesConnectedSnapshotThroughCommandRunner() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appending(path: "opencode")
        try Data("""
        #!/bin/sh
        [ "$1" = "auth" ] && [ "$2" = "list" ] || exit 2
        cat <<'OUTPUT'
        ┌  Credentials ~/.local/share/opencode/auth.json
        │
        ●  OpenAI oauth
        │
        └  1 credentials
        OUTPUT
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let descriptor = try XCTUnwrap(HarnessCatalog.builtIns.first { $0.id == .openCode })
        let snapshot = await HarnessAccountBroker().snapshot(for: descriptor, executableURL: executable)
        XCTAssertEqual(snapshot.state, .signedIn)
        XCTAssertTrue(snapshot.canLogout)
        XCTAssertTrue(snapshot.canLogin)
    }

    func testAntigravityAccountTruthUsesKeychainItemIdentityWithoutCredentialData() {
        XCTAssertEqual(
            HarnessAccountBroker.antigravityCredentialState(keychainStatus: errSecSuccess),
            .signedIn
        )
        XCTAssertEqual(
            HarnessAccountBroker.antigravityCredentialState(keychainStatus: errSecItemNotFound),
            .signedOut
        )
        XCTAssertEqual(
            HarnessAccountBroker.antigravityCredentialState(keychainStatus: errSecInteractionNotAllowed),
            .unknown
        )

        let signedInWithEmail = HarnessAccountBroker.antigravityAccountCheck(
            AccountCommandResult(exitCode: 0, output: "Already authenticated as owner@example.test.\n"),
            fallbackState: .signedOut
        )
        XCTAssertEqual(signedInWithEmail.state, .signedIn)
        XCTAssertEqual(signedInWithEmail.accountLabel, "owner@example.test")

        let signedInWithoutEmail = HarnessAccountBroker.antigravityAccountCheck(
            AccountCommandResult(exitCode: 0, output: "Already authenticated.\n"),
            fallbackState: .signedOut
        )
        XCTAssertEqual(signedInWithoutEmail.state, .signedIn)
        XCTAssertNil(signedInWithoutEmail.accountLabel)

        let rejectedTokenLookalike = HarnessAccountBroker.antigravityAccountCheck(
            AccountCommandResult(exitCode: 0, output: "Already authenticated as ya29.secret-token-value.\n"),
            fallbackState: .signedIn
        )
        XCTAssertEqual(rejectedTokenLookalike.state, .signedIn)
        XCTAssertNil(rejectedTokenLookalike.accountLabel)

        let unsupportedFallback = HarnessAccountBroker.antigravityAccountCheck(
            AccountCommandResult(exitCode: 2, output: "Unknown AGY_CLI_CDE_AUTH_ACTION: \"check\"\n"),
            fallbackState: .signedIn
        )
        XCTAssertEqual(unsupportedFallback.state, .signedIn)
        XCTAssertNil(unsupportedFallback.accountLabel)
    }

    func testMuseCodeAccountBoundaryFailsClosedWithoutReadingCredentials() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "nhc-muse-account-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appending(path: "muse")
        XCTAssertTrue(FileManager.default.createFile(atPath: executable.path, contents: Data()))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executable.path
        )

        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .museCode))
        let broker = HarnessAccountBroker()
        let snapshot = await broker.snapshot(for: descriptor, executableURL: executable)

        XCTAssertEqual(snapshot.state, .unknown)
        XCTAssertEqual(snapshot.harness, .museCode)
        XCTAssertTrue(snapshot.canLogin)
        XCTAssertFalse(snapshot.canLogout)
        let loginCommand = await broker.loginCommand(
            for: .museCode,
            executableURL: executable
        )
        let logoutCommand = await broker.logoutCommand(
            for: .museCode,
            executableURL: executable
        )
        XCTAssertEqual(loginCommand?.arguments, ["login"])
        XCTAssertNil(loginCommand?.initialInput)
        XCTAssertEqual(logoutCommand?.arguments, ["logout"])
    }

    func testProviderConnectionPresentationDoesNotCallOpenCodeOrPiAProductAccount() {
        let openCode = HarnessAccountSnapshot(
            id: "opencode",
            harness: .openCode,
            providerID: nil,
            state: .signedOut,
            accountLabel: nil,
            detail: "No provider",
            credentialOwner: "OpenCode",
            checkedAt: Date(timeIntervalSince1970: 0),
            usage: [],
            canLogin: true,
            canLogout: false
        )
        let codex = HarnessAccountSnapshot.unavailable(
            for: HarnessCatalog.descriptor(for: .codex)!
        )

        XCTAssertEqual(
            AccountConnectionPresentation.status(for: openCode),
            L10n.string("Provider not connected")
        )
        XCTAssertEqual(
            AccountConnectionPresentation.connectAction(for: .pi),
            L10n.string("Connect provider")
        )
        XCTAssertEqual(
            AccountConnectionPresentation.connectAction(for: .codex),
            L10n.string("Sign in")
        )
        XCTAssertEqual(AccountConnectionPresentation.connectAction(for: .openCode), L10n.string("Connect provider"))
        XCTAssertEqual(AccountConnectionPresentation.status(for: codex), codex.state.displayName)
        XCTAssertTrue(AccountConnectionPresentation.usesProviderLanguage(.hermes))
    }

    func testAHarnessCountsAsConnectedWhenOneOfItsAccountsIs() {
        func account(_ state: AccountAuthState) -> AccountChoice {
            AccountChoice(harness: .codex, connection: nil, snapshot: HarnessAccountSnapshot(
                id: "codex", harness: .codex, providerID: nil, state: state, accountLabel: nil, detail: "",
                credentialOwner: "Codex", checkedAt: .distantPast, usage: [], canLogin: false, canLogout: false))
        }
        let mixed = [account(.signedOut), account(.signedIn)]
        XCTAssertEqual(AccountConnectionPresentation.state(of: mixed), .signedIn)
        XCTAssertEqual(AccountConnectionPresentation.status(of: mixed), L10n.string("Connected"))
        XCTAssertEqual(AccountConnectionPresentation.state(of: [account(.actionRequired), account(.signedOut)]), .actionRequired)
        XCTAssertEqual(AccountConnectionPresentation.status(of: []), AccountAuthState.unknown.displayName)
    }

    func testAnAccountsLimitsAndTotalsAreReadWithoutItsDays() {
        func metric(_ id: String, _ evidence: UsageEvidenceKind) -> AccountUsageMetric {
            AccountUsageMetric(id: id, label: id, usedFraction: nil, detail: "", resetsAt: nil, evidence: evidence)
        }
        let snapshot = HarnessAccountSnapshot(
            id: "codex", harness: .codex, providerID: nil, state: .signedIn, accountLabel: nil, detail: "",
            credentialOwner: "Codex", checkedAt: .distantPast,
            usage: [metric("weekly", .exactQuota), metric("lifetime", .accountUsage),
                    metric(HarnessAccountBroker.dailyUsageIDPrefix + "2026-01-01", .accountUsage)],
            canLogin: false, canLogout: true)
        XCTAssertEqual(snapshot.quotas.map(\.id), ["weekly"])
        XCTAssertEqual(snapshot.usageTotals.map(\.id), ["lifetime"])
    }

    func testProviderAccessibilityUsesConnectionLanguage() {
        let snapshot = HarnessAccountSnapshot(
            id: "pi:openai-codex",
            harness: .pi,
            providerID: "openai-codex",
            state: .signedIn,
            accountLabel: nil,
            detail: "OAuth ready",
            credentialOwner: "Pi",
            checkedAt: Date(timeIntervalSince1970: 0),
            usage: [],
            canLogin: false,
            canLogout: true
        )

        let value = AccountAccessibilityProjection.value(for: snapshot)
        XCTAssertTrue(value.contains(L10n.string("Provider connected")))
        XCTAssertFalse(value.contains(L10n.string("Signed in")))
    }

    func testSuccessfulModelOrProviderListingDoesNotProveAuthentication() {
        let successfulListing = AccountCommandResult(
            exitCode: 0,
            output: "Available models:\nmodel-a\nmodel-b\n"
        )

        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .grokBuild,
                result: successfulListing
            ),
            .unknown
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .antigravityCLI,
                result: successfulListing
            ),
            .unknown
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .kimiCode,
                result: AccountCommandResult(
                    exitCode: 0,
                    output: "Providers:\nmoonshot\nopenai\n"
                )
            ),
            .unknown
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .kimiCode,
                result: AccountCommandResult(
                    exitCode: 0,
                    output: "managed:kimi-code  type=kimi  models=3  source=oauth\n\nDefault model: kimi-code/k2\n"
                )
            ),
            .signedIn
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .kimiCode,
                result: AccountCommandResult(exitCode: 0, output: "No providers configured.\n")
            ),
            .signedOut
        )
        for (exitCode, output, state) in [
            (Int32(1), "Not logged in\n", AccountAuthState.signedOut),
            (0, "Logged in with Builder ID\nEmail: owner@example.test\n", .signedIn),
            (0, "Authenticated with API key\n", .signedIn),
            (0, "Not authenticated with any method\n", .signedOut),
            (0, "  Logged in with Builder ID\n", .signedIn),
            (1, "Logged in with Builder ID\n", .unknown),
            (0, "kiro-cli 3.5.0\n", .unknown)
        ] {
            XCTAssertEqual(HarnessAccountBroker.commandAccountState(
                for: .kiroCLI, result: AccountCommandResult(exitCode: exitCode, output: output)), state, output)
        }
        XCTAssertEqual(HarnessAccountBroker.kiroAccountEmail(
            from: "Logged in with Builder ID\nEmail: owner@example.test\n"), "owner@example.test")
        XCTAssertNil(HarnessAccountBroker.kiroAccountEmail(
            from: "Logged in with IAM Identity Center (https://example.awsapps.com/start)\nProfile: work\n"))
    }

    func testCommandAccountStateRequiresExplicitPositiveOrNegativeEvidence() {
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .claudeCode,
                result: AccountCommandResult(
                    exitCode: 0,
                    output: #"{"loggedIn":true,"subscriptionType":"pro"}"#
                )
            ),
            .signedIn
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .cursorAgent,
                result: AccountCommandResult(exitCode: 0, output: "Logged in as owner@example.test")
            ),
            .signedIn
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .cursorAgent,
                result: AccountCommandResult(
                    exitCode: 0,
                    output: #"{"status":"authenticated","message":"Logged in"}"#
                )
            ),
            .signedIn
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .cursorAgent,
                result: AccountCommandResult(
                    exitCode: 0,
                    output: #"{"status":"unauthenticated","message":"Not logged in"}"#
                )
            ),
            .signedOut
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .openCode,
                result: AccountCommandResult(exitCode: 0, output: "0 credentials")
            ),
            .signedOut
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .claudeCode,
                result: AccountCommandResult(
                    exitCode: 0,
                    output: #"{"loggedIn": false}"#
                )
            ),
            .signedOut
        )
        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .openCode,
                result: AccountCommandResult(exitCode: 1, output: "unexpected response")
            ),
            .unknown
        )
    }

    func testGrokCredentialPresenceUsesMetadataWithoutReadingCredentialValues() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(
            HarnessAccountBroker.grokCredentialState(
                environment: ["GROK_HOME": root.path(percentEncoded: false)],
                fileManager: .default
            ).state,
            .signedOut
        )
        let authURL = root.appending(path: "auth.json")
        try Data("{}\n".utf8).write(to: authURL)
        XCTAssertEqual(
            HarnessAccountBroker.grokCredentialState(environment: ["GROK_HOME": root.path(percentEncoded: false)]).state,
            .signedOut, "grok logout leaves an empty object behind"
        )
        try Data("opaque credential payload".utf8).write(to: authURL)
        XCTAssertEqual(
            HarnessAccountBroker.grokCredentialState(
                environment: ["GROK_HOME": root.path(percentEncoded: false)],
                fileManager: .default
            ).state,
            .signedIn
        )

        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .grokBuild))
        func account(_ home: URL) -> HarnessAccountBroker {
            HarnessAccountBroker(connection: ProviderConnection(id: UUID().uuidString, name: "B", harness: .grokBuild,
                providerID: nil, homePath: home.path(percentEncoded: false), credentialSelector: nil))
        }
        let empty = root.appending(path: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let signedIn = await account(root).snapshot(for: descriptor, executableURL: authURL)
        XCTAssertEqual(signedIn.state, .signedIn)
        XCTAssertTrue(signedIn.canLogout)
        let signedOut = await account(empty).snapshot(for: descriptor, executableURL: authURL)
        XCTAssertEqual(signedOut.state, .signedOut)
    }

    func testGrokPlanLookupWaitsForTheServiceTheUserAlreadyRuns() throws {
        let home = URL(filePath: "/tmp/yg-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = ["GROK_HOME": home.path(percentEncoded: false)]
        XCTAssertEqual(HarnessAccountBroker.grokHome(environment: ["HOME": "/tmp/u"])?.path(percentEncoded: false), "/tmp/u/.grok/")
        XCTAssertFalse(HarnessAccountBroker.grokServiceIsRunning(environment: environment))
        let socketPath = home.appending(path: "leader.sock").path(percentEncoded: false)
        XCTAssertTrue(FileManager.default.createFile(atPath: socketPath, contents: Data()))
        XCTAssertFalse(HarnessAccountBroker.grokServiceIsRunning(environment: environment))
        try FileManager.default.removeItem(atPath: socketPath)

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: socketPath.utf8.prefix(buffer.count - 1))
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertTrue(HarnessAccountBroker.grokServiceIsRunning(environment: environment))
    }

    func testGrokEnvironmentAPIKeyCountsAsConfiguredWithoutPersistedOAuth() {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let credential = HarnessAccountBroker.grokCredentialState(
            environment: ["GROK_HOME": home.path(percentEncoded: false), "XAI_API_KEY": "configured"])
        XCTAssertEqual(credential.state, .signedIn)
        XCTAssertFalse(credential.canLogout)
    }

    func testStructuredAccountTruthWinsOverUnrelatedCommandNoise() {
        let output = """
        Warning: optional helper is not authenticated.
        {
          "loggedIn": true,
          "authMethod": "claude.ai",
          "email": "owner@example.test"
        }
        Update check complete.
        """

        XCTAssertEqual(
            HarnessAccountBroker.commandAccountState(
                for: .claudeCode,
                result: AccountCommandResult(exitCode: 0, output: output)
            ),
            .signedIn
        )
    }

    func testLoginOutputStripsTerminalEscapesAndFindsDeviceURL() {
        let value = "\u{1B}[32mOpen https://auth.example.test/device\u{1B}[0m\r\n"
        XCTAssertEqual(
            AccountLoginController.stripANSI(value),
            "Open https://auth.example.test/device\n"
        )
        XCTAssertEqual(
            AccountLoginController.firstHTTPSURL(in: value)?.absoluteString,
            "https://auth.example.test/device"
        )
        let policies = "https://antigravity.google/terms https://cloud.google.com/terms/ https://example.test/privacy"
        XCTAssertNil(AccountLoginController.firstHTTPSURL(in: policies))
        XCTAssertEqual(AccountLoginController.firstHTTPSURL(in: policies + " https://accounts.google.com/login")?.host,
                       "accounts.google.com")
        XCTAssertFalse(AccountLoginController.outputRequiresInput("Select login method:\n● Google\n○ Enter API key",
                                                                  automaticPrompt: "Select login method:"))
        XCTAssertTrue(AccountLoginController.outputRequiresInput("Select login method:\n● Google\n○ Key\nNext\n● A\n○ B",
                                                                 automaticPrompt: "Select login method:"))
        XCTAssertTrue(AccountLoginController.outputRequiresInput(
            "Login method\n● ChatGPT Pro/Plus (browser)\n○ Manually enter API Key"
        ))
        XCTAssertTrue(AccountLoginController.outputRequiresInput("Select authentication method for Anthropic:"))
        XCTAssertFalse(AccountLoginController.outputRequiresInput(
            "Preparing browser authentication…"
        ))
    }

    func testBothAddressReadersFindTheSameSignInPage() {
        let long = "https://claude.ai/oauth/authorize?code=true&scope=user%3Aprofile&state=" + String(repeating: "x", count: 300)
        let printed: [(output: String, address: String?)] = [
            ("\u{1B}[32mOpen https://auth.example.test/device\u{1B}[0m\r\n", "https://auth.example.test/device"),
            ("If the browser didn't open, visit: \(long)\n\nPaste code here if prompted > ", long),
            ("Visit (https://example.test/device).", "https://example.test/device"),
            ("Docs: https://docs.example.test/start and https://example.test/device", "https://example.test/device"),
            ("https://example.test/home https://accounts.example.test/x", "https://accounts.example.test/x"),
            ("Read https://example.test/privacy", nil),
            ("Listening on http://localhost:1455/auth", nil),
            ("No address", nil)
        ]
        for (output, address) in printed {
            XCTAssertEqual(AccountLoginController.firstHTTPSURL(in: output)?.absoluteString, address, output)
            XCTAssertEqual(AccountLoginController.firstSignInPage(of: AccountLoginController.addresses(in: output))?.absoluteString,
                           address, output)
        }
        let first = URL(string: "https://example.test/home")
        XCTAssertEqual(AccountLoginController.signInPage(in: "https://example.test/other", after: first), first)
        XCTAssertEqual(AccountLoginController.signInPage(in: "https://example.test/login", after: first)?.path, "/login")
        let half = URL(string: "https://example.test/oauth/authorize?client")
        XCTAssertEqual(AccountLoginController.signInPage(in: "https://example.test/oauth/authorize?client_id=1", after: half)?.query,
                       "client_id=1")
        XCTAssertEqual(AccountLoginController.signInPage(in: "https://example.test/device", after: half), half)
        XCTAssertEqual(AccountLoginController.signInPage(in: "", after: half), half)
    }

    func testDeviceCodesKeepTheirPrintedFormatAndExcludeProse() {
        for code in ["123 456", "ABCD-1234", "8F2K-9P1Q", "ABCD-EFGH", "A1B2C3"] {
            XCTAssertEqual(AccountLoginController.firstDeviceCode(in: "Matching code: \(code)\nCheck the same code.\n\nPress q"), code)
        }
        for prose in ["Claude Code login", "OpenCode auth", "Kimi Code needs input", "Muse Code AUTH",
                      "code.\n\nPRESS", "code: Ab12", "code: ABCD-Efgh", "OpenCode: 123456"] {
            XCTAssertNil(AccountLoginController.firstDeviceCode(in: prose), prose)
        }
    }

    func testInputRecognitionUsesTheCurrentTerminalPrompt() {
        for prompt in ["◆  Select credential\n│  ● Example\n│", "Select credential", "Continue? [y/N]",
                       "Continue? [Y/n]", "Enter Start URL:", "Enter Region:", "Press Enter to continue"] {
            XCTAssertTrue(AccountLoginController.outputRequiresInput(prompt), prompt)
            XCTAssertFalse(AccountLoginController.outputRequiresInput(prompt + "\nConnecting…"), prompt)
        }
        XCTAssertFalse(AccountLoginController.outputRequiresInput("◇  Select credential\n│  Example"))
        XCTAssertFalse(AccountLoginController.outputRequiresInput("Continue? [Y/n] y"))
        XCTAssertFalse(AccountLoginController.outputRequiresInput("Enter Region: us-east-1"))
    }

    func testGuidedPickersRecognizeTheActiveQuestionAboveOptionsAndFooters() {
        for edge in ["└", "╰"] {
            let clack = "◆  Select credential\n│  ● Example\n\(edge)"
            XCTAssertTrue(AccountLoginController.outputRequiresInput(clack))
            XCTAssertFalse(AccountLoginController.outputRequiresInput(clack + "  Done"))
            XCTAssertTrue(AccountLoginController.outputRequiresInput("◆  Select credential\n│  Example\n\(edge)"))
        }
        for prompt in ["? Enter Start URL:", "? Enter Region:", "? Select login method",
                       "> Choose a provider", "❯ Press Enter to continue"] {
            XCTAssertTrue(AccountLoginController.outputRequiresInput(prompt), prompt)
        }
        let header = "Select login method:"
        for choices in ["❯ 1. Option A\n  2. Option B", "> Option A\n  Option B", "1) Option A\n2) Option B"] {
            for footer in ["", "\nUse ↑/↓ to navigate…"] {
                let menu = header + "\n" + choices + footer
                XCTAssertTrue(AccountLoginController.outputRequiresInput(menu), menu)
                XCTAssertFalse(AccountLoginController.outputRequiresInput(menu, automaticPrompt: header), menu)
                for end in ["\n  Opening browser…", "\nConnecting…", "\n✔ Done", "\n◇ Selected"] {
                    XCTAssertFalse(AccountLoginController.outputRequiresInput(menu + end), menu + end)
                }
            }
        }
    }

    func testSnapshotsEncodeNoCredentialFields() throws {
        let snapshot = HarnessAccountSnapshot(
            id: "pi:openai-codex",
            harness: .pi,
            providerID: "openai-codex",
            state: .signedOut,
            accountLabel: nil,
            detail: "credentials_not_configured",
            credentialOwner: "Pi",
            checkedAt: Date(timeIntervalSince1970: 0),
            usage: [],
            canLogin: true,
            canLogout: false
        )
        let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertFalse(encoded.contains("access_token"))
        XCTAssertFalse(encoded.contains("refresh_token"))
        XCTAssertFalse(encoded.contains("apiKey"))
    }

    func testCodexAccountUsageProjectsLockedSummaryAndDailyBuckets() {
        let usage = HarnessAccountBroker.codexAccountUsage(from: .object([
            "summary": .object([
                "lifetimeTokens": .integer(12_345),
                "peakDailyTokens": .integer(900),
                "currentStreakDays": .integer(3),
                "longestStreakDays": .integer(8)
            ]),
            "dailyUsageBuckets": .array([
                .object([
                    "startDate": .string("2026-08-15"),
                    "tokens": .integer(420)
                ])
            ])
        ]))

        XCTAssertEqual(
            usage.map(\.id),
            [
                "account-lifetime",
                "account-peak-daily",
                "account-current-streak",
                "account-longest-streak",
                "account-daily-2026-08-15"
            ]
        )
        XCTAssertEqual(usage[0].detail, L10n.format("%lld tokens", Int64(12_345)))
        XCTAssertEqual(usage[2].detail, L10n.format("%lld days", Int64(3)))
        XCTAssertTrue(usage.allSatisfy { $0.evidence == .accountUsage })
        XCTAssertTrue(usage.allSatisfy { $0.usedFraction == nil })
    }

    func testCodexAccountUsageIgnoresUnsupportedOrPartialRows() {
        let usage = HarnessAccountBroker.codexAccountUsage(from: .object([
            "summary": .object(["lifetimeTokens": .string("not-an-integer")]),
            "dailyUsageBuckets": .array([
                .object(["startDate": .string("missing-tokens")]),
                .object(["tokens": .integer(10)])
            ])
        ]))

        XCTAssertTrue(usage.isEmpty)
    }

    func testLocalSessionUsageProjectsExactCodexBreakdownWithoutQuotaClaim() throws {
        let session = SessionRecord(
            id: UUID(uuidString: "00000000-0000-0000-0000-00000000AA01")!,
            harness: .codex,
            workspaceURL: URL(filePath: "/tmp/yardlet-fixture"),
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
            title: "Local task",
            status: .ready,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 1),
            providerSessionID: "thread-local"
        )
        let usage = CodexThreadTokenUsage(
            total: CodexTokenUsageBreakdown(
                inputTokens: 100,
                cachedInputTokens: 20,
                cacheWriteInputTokens: 4,
                outputTokens: 50,
                reasoningOutputTokens: 10,
                totalTokens: 164
            ),
            last: CodexTokenUsageBreakdown(
                inputTokens: 40,
                cachedInputTokens: 8,
                cacheWriteInputTokens: 2,
                outputTokens: 20,
                reasoningOutputTokens: 5,
                totalTokens: 67
            ),
            modelContextWindow: 128_000
        )
        let state = CodexTaskState(
            thread: CodexThreadState(
                id: "thread-local",
                sessionID: "thread-local",
                name: nil,
                preview: "",
                workspacePath: session.workspaceURL.path,
                cliVersion: nil,
                modelProvider: nil,
                parentThreadID: nil,
                forkedFromID: nil,
                status: .idle,
                canAcceptDirectInput: true,
                createdAt: nil,
                updatedAt: nil,
                turns: [CodexTurnState(
                    id: "turn-local",
                    status: .completed,
                    startedAt: nil,
                    completedAt: nil,
                    durationMilliseconds: nil,
                    itemsView: .full,
                    items: [],
                    itemsNextCursor: nil,
                    plan: nil,
                    tokenUsage: usage,
                    error: nil,
                    raw: .object([:])
                )],
                turnsNextCursor: nil,
                turnsBackwardsCursor: nil,
                itemsBackwardsCursor: nil,
                raw: .object([:])
            )
        )

        let overview = try XCTUnwrap(
            LocalSessionUsageProjection.overview(session: session, state: state)
        )

        XCTAssertEqual(overview.sessionID, session.id)
        XCTAssertEqual(overview.taskTitle, session.title)
        XCTAssertEqual(overview.metrics.map(\.id), [
            "local-last-total",
            "local-cumulative-total",
            "local-last-input",
            "local-last-cached-input",
            "local-last-cache-hit",
            "local-last-cache-write",
            "local-last-output",
            "local-last-reasoning",
            "local-context-window"
        ])
        XCTAssertEqual(overview.metrics.first?.detail, L10n.format("%lld tokens", Int64(67)))
        XCTAssertEqual(
            overview.metrics.first(where: { $0.id == "local-last-cache-hit" })?.detail,
            L10n.format("%.1f%% of input", 20.0)
        )
        XCTAssertTrue(overview.metrics.allSatisfy { $0.evidence == .localSession })
        XCTAssertTrue(overview.metrics.allSatisfy { $0.usedFraction == nil && $0.resetsAt == nil })
    }

    func testCacheHitFractionRequiresProviderCountsToFormAValidSubset() {
        func usage(input: Int64, cached: Int64) -> CodexTokenUsageBreakdown {
            CodexTokenUsageBreakdown(
                inputTokens: input,
                cachedInputTokens: cached,
                cacheWriteInputTokens: 0,
                outputTokens: 0,
                reasoningOutputTokens: 0,
                totalTokens: input
            )
        }

        XCTAssertEqual(usage(input: 40, cached: 8).cacheHitFraction, 0.2)
        XCTAssertEqual(usage(input: 40, cached: 0).cacheHitFraction, 0)
        XCTAssertNil(usage(input: 0, cached: 0).cacheHitFraction)
        XCTAssertNil(usage(input: 40, cached: -1).cacheHitFraction)
        XCTAssertNil(usage(input: 40, cached: 41).cacheHitFraction)
    }

    func testLocalSessionUsageDoesNotInventDataForOtherHarnessOrMissingUsage() {
        let session = SessionRecord(
            id: UUID(),
            harness: .claudeCode,
            workspaceURL: URL(filePath: "/tmp/yardlet-fixture"),
            runtimeExecutableURL: URL(filePath: "/usr/bin/true"),
            title: "Claude task",
            status: .ready,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 1),
            providerSessionID: nil
        )

        XCTAssertNil(LocalSessionUsageProjection.overview(session: session, state: .empty))
        XCTAssertNil(LocalSessionUsageProjection.overview(session: nil, state: .empty))
    }

    func testAccountAccessibilityProjectionCombinesOnlyNonSecretCardFields() throws {
        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .codex))
        let snapshot = HarnessAccountSnapshot(
            id: descriptor.id.rawValue,
            harness: descriptor.id,
            providerID: "openai-codex",
            state: .signedIn,
            accountLabel: "fixture@example.test",
            detail: "Pro plan",
            credentialOwner: "Codex CLI",
            checkedAt: Date(timeIntervalSince1970: 1_755_321_600),
            usage: [],
            canLogin: false,
            canLogout: true
        )

        let value = AccountAccessibilityProjection.value(for: snapshot)
        XCTAssertTrue(value.contains(snapshot.state.displayName))
        XCTAssertTrue(value.contains(snapshot.detail))
        XCTAssertTrue(value.contains(ProviderConnection.providerDisplayName(snapshot.providerID)))
        XCTAssertTrue(value.contains(snapshot.credentialOwner))
        XCTAssertTrue(value.contains(snapshot.accountLabel ?? ""))
    }

    func testAccountUsageAccessibilityProjectionCombinesEvidenceDetailAndReset() {
        let metric = AccountUsageMetric(
            id: "codex-quota",
            label: "Codex weekly",
            usedFraction: 0.42,
            detail: "42% used",
            resetsAt: Date(timeIntervalSince1970: 1_755_321_600),
            evidence: .exactQuota
        )

        let value = AccountUsageAccessibilityProjection.value(for: metric)

        XCTAssertTrue(value.contains(metric.evidence.displayName))
        XCTAssertTrue(value.contains(L10n.format("%.0f%% remaining", 58.0)), value)
        XCTAssertFalse(value.contains(metric.detail), value)
        XCTAssertTrue(value.contains(L10n.format(
            "Resets %@",
            metric.resetsAt!.formatted(date: .abbreviated, time: .shortened)
        )))
    }

    func testAccountUsageAccessibilityProjectionDoesNotInventResetForHistoryMetric() {
        let metric = AccountUsageMetric(
            id: "account-lifetime",
            label: "Lifetime tokens",
            usedFraction: nil,
            detail: "12,345 tokens",
            resetsAt: nil,
            evidence: .accountUsage
        )

        let value = AccountUsageAccessibilityProjection.value(for: metric)

        XCTAssertTrue(value.contains(metric.evidence.displayName))
        XCTAssertTrue(value.contains(metric.detail))
        XCTAssertEqual(value, [metric.evidence.displayName, metric.detail].joined(separator: ", "))
    }

    func testCodexRateLimitUsageFallsBackToInstalledSingleBucketView() {
        let usage = HarnessAccountBroker.codexRateLimitUsage(from: .object([
            "rateLimits": .object([
                "limitId": .string("codex"),
                "limitName": .string("Codex weekly"),
                "primary": .object([
                    "usedPercent": .integer(42),
                    "resetsAt": .integer(1_800_000_000)
                ])
            ])
        ]))

        XCTAssertEqual(usage.count, 1)
        XCTAssertEqual(usage.first?.id, "codex:primary")
        XCTAssertEqual(usage.first?.usedFraction, 0.42)
        XCTAssertEqual(usage.first?.detail, L10n.format("%.0f%% remaining", 58.0))
        XCTAssertEqual(usage.first?.evidence, .exactQuota)
    }

    func testCodexRateLimitUsagePrefersKeyedBucketsWhenBothViewsExist() {
        let usage = HarnessAccountBroker.codexRateLimitUsage(from: .object([
            "rateLimits": .object([
                "limitId": .string("legacy"),
                "primary": .object(["usedPercent": .integer(99)])
            ]),
            "rateLimitsByLimitId": .object([
                "codex": .object([
                    "limitName": .string("Codex"),
                    "primary": .object(["usedPercent": .integer(7)])
                ])
            ])
        ]))

        XCTAssertEqual(usage.map(\.id), ["codex:primary"])
        XCTAssertEqual(usage.first?.usedFraction, 0.07)
    }

    func testCodexRateLimitNotificationMergesSparseWindowWithoutErasingMetadata() {
        let previous = JSONValue.object([
            "rateLimits": .object([
                "limitId": .string("codex"),
                "limitName": .string("Codex weekly"),
                "planType": .string("pro"),
                "primary": .object([
                    "usedPercent": .integer(42),
                    "resetsAt": .integer(1_800_000_000),
                    "windowDurationMins": .integer(10_080)
                ])
            ]),
            "rateLimitsByLimitId": .object([
                "codex": .object([
                    "limitId": .string("codex"),
                    "limitName": .string("Codex weekly"),
                    "primary": .object([
                        "usedPercent": .integer(42),
                        "resetsAt": .integer(1_800_000_000)
                    ])
                ])
            ])
        ])
        let update = JSONValue.object([
            "rateLimits": .object([
                "limitId": .string("codex"),
                "limitName": .null,
                "primary": .object([
                    "usedPercent": .integer(75),
                    "resetsAt": .null
                ])
            ])
        ])

        let merged = HarnessAccountBroker.mergedCodexRateLimits(
            previous: previous,
            update: update
        )
        XCTAssertEqual(merged?["rateLimits"]?["limitName"]?.stringValue, "Codex weekly")
        XCTAssertEqual(merged?["rateLimits"]?["primary"]?["usedPercent"]?.integerValue, 75)
        XCTAssertEqual(
            merged?["rateLimits"]?["primary"]?["resetsAt"]?.integerValue,
            1_800_000_000
        )
        XCTAssertEqual(
            merged?["rateLimitsByLimitId"]?["codex"]?["primary"]?["usedPercent"]?.integerValue,
            75
        )
    }

    func testCodexRateLimitNotificationDoesNotGuessAmongMultipleUnknownBuckets() {
        let previous = JSONValue.object([
            "rateLimits": .object([
                "primary": .object(["usedPercent": .integer(12)])
            ]),
            "rateLimitsByLimitId": .object([
                "codex": .object(["primary": .object(["usedPercent": .integer(12)])]),
                "other": .object(["primary": .object(["usedPercent": .integer(34)])])
            ])
        ])
        let update = JSONValue.object([
            "rateLimits": .object([
                "primary": .object(["usedPercent": .integer(90)])
            ])
        ])

        let merged = HarnessAccountBroker.mergedCodexRateLimits(
            previous: previous,
            update: update
        )
        XCTAssertEqual(
            merged?["rateLimitsByLimitId"]?["codex"]?["primary"]?["usedPercent"]?.integerValue,
            12
        )
        XCTAssertEqual(
            merged?["rateLimitsByLimitId"]?["other"]?["primary"]?["usedPercent"]?.integerValue,
            34
        )
    }

    func testCodexBrowserSignInOpensCodexsAddressAndEndsOnThatLoginsCompletion() async throws {
        func transport() -> FakeCodexAccountTransport {
            FakeCodexAccountTransport(responses: [
                "initialize": [.object([:])],
                "account/login/start": [.object([
                    "type": .string("chatgpt"), "loginId": .string("login-1"),
                    "authUrl": .string("https://auth.example.test/oauth/authorize?state=1")
                ])],
                "account/login/cancel": [.object([:])]
            ])
        }
        let completed = transport()
        let opened = OpenedAddresses()
        let signIn = CodexBrowserSignIn(executableURL: URL(filePath: "/tmp/codex"), transport: completed)
        let run = Task { await signIn.run { await opened.add($0) } }
        try await waitUntil { await opened.urls.count == 1 }
        await completed.emit(method: "account/login/completed",
                             params: .object(["loginId": .string("login-0"), "success": .bool(false)]))
        await completed.emit(method: "account/login/completed",
                             params: .object(["loginId": .string("login-1"), "success": .bool(true)]))
        let outcome = await run.value
        XCTAssertEqual(outcome, .signedIn)
        let openedURLs = await opened.urls
        XCTAssertEqual(openedURLs, [URL(string: "https://auth.example.test/oauth/authorize?state=1")!])
        let start = await completed.requests.first { $0.method == "account/login/start" }
        XCTAssertEqual(start?.params, .object(["type": .string("chatgpt")]))
        let stopped = await completed.didStop
        XCTAssertTrue(stopped)

        let cancelled = transport()
        let waiting = CodexBrowserSignIn(executableURL: URL(filePath: "/tmp/codex"), transport: cancelled)
        let cancelledOpened = OpenedAddresses()
        let cancelledRun = Task { await waiting.run { await cancelledOpened.add($0) } }
        try await waitUntil { await cancelledOpened.urls.count == 1 }
        await waiting.cancel()
        let cancelledOutcome = await cancelledRun.value
        XCTAssertEqual(cancelledOutcome, .cancelled)
        let cancel = await cancelled.requests.first { $0.method == "account/login/cancel" }
        XCTAssertEqual(cancel?.params, .object(["loginId": .string("login-1")]))

        let device = FakeCodexAccountTransport(responses: [
            "initialize": [.object([:])],
            "account/login/start": [.object([
                "type": .string("chatgptDeviceCode"), "loginId": .string("login-2"),
                "verificationUrl": .string("https://auth.example.test/codex/device"), "userCode": .string("ABCD-1234")
            ])]
        ])
        let shown = OpenedAddresses()
        let deviceSignIn = CodexBrowserSignIn(executableURL: URL(filePath: "/tmp/codex"), transport: device)
        let deviceRun = Task {
            await deviceSignIn.runDeviceCode { address, code in
                await shown.add(URL(string: address.absoluteString + "#" + code)!)
            }
        }
        try await waitUntil { await shown.urls.count == 1 }
        await device.emit(method: "account/login/completed",
                          params: .object(["loginId": .string("login-2"), "success": .bool(true)]))
        let deviceOutcome = await deviceRun.value
        XCTAssertEqual(deviceOutcome, .signedIn)
        let shownURLs = await shown.urls
        XCTAssertEqual(shownURLs, [URL(string: "https://auth.example.test/codex/device#ABCD-1234")!])
        let deviceStart = await device.requests.first { $0.method == "account/login/start" }
        XCTAssertEqual(deviceStart?.params, .object(["type": .string("chatgptDeviceCode")]))
    }

    func testCodexAccountMonitorPublishesInitialSnapshotAndSparseUpdates() async throws {
        let transport = FakeCodexAccountTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "account/read": [
                .object([
                    "account": .object([
                        "email": .string("owner@example.test"),
                        "planType": .string("pro")
                    ])
                ]),
                .object([
                    "account": .object([
                        "email": .string("updated@example.test"),
                        "planType": .string("team")
                    ])
                ])
            ],
            "account/rateLimits/read": [.object([
                "rateLimits": .object([
                    "limitId": .string("codex"),
                    "limitName": .string("Codex weekly"),
                    "primary": .object(["usedPercent": .integer(20)])
                ])
            ])]
        ])
        let monitor = CodexAccountMonitor(
            executableURL: URL(filePath: "/tmp/codex"),
            transport: transport
        )
        let stream = try await monitor.start()
        var iterator = stream.makeAsyncIterator()
        let initialValue = await iterator.next()
        let initial = try XCTUnwrap(initialValue)
        XCTAssertEqual(initial.accountLabel, "owner@example.test")
        XCTAssertEqual(initial.usage.first?.usedFraction, 0.2)

        await transport.emit(
            method: "account/rateLimits/updated",
            params: .object([
                "rateLimits": .object([
                    "limitId": .string("codex"),
                    "primary": .object(["usedPercent": .integer(80)])
                ])
            ])
        )
        let updatedValue = await iterator.next()
        let updated = try XCTUnwrap(updatedValue)
        XCTAssertEqual(updated.usage.first?.usedFraction, 0.8)

        await transport.emit(
            method: "account/updated",
            params: .object(["planType": .string("team")])
        )
        let accountUpdatedValue = await iterator.next()
        let accountUpdated = try XCTUnwrap(accountUpdatedValue)
        XCTAssertEqual(accountUpdated.accountLabel, "updated@example.test")

        await monitor.stop()
        let didStop = await transport.didStop
        XCTAssertTrue(didStop)
        let requestMethods = await transport.requestMethods
        XCTAssertFalse(requestMethods.contains("thread/start"))
        XCTAssertFalse(requestMethods.contains("turn/start"))
    }

    func testCodexAccountMonitorPublishesSignedOutOnTokenExpiry() async throws {
        let transport = FakeCodexAccountTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "account/read": [.object([
                "account": .object([
                    "email": .string("expired@example.test"),
                    "planType": .string("pro")
                ])
            ])]
        ])
        await transport.setError(
            CodexRPCRequestFailure(requestID: 3, payload: .object([
                "message": .string("Failed to refresh token: Your access token could not be refreshed. Please log out and sign in again.")
            ])),
            for: "account/rateLimits/read"
        )
        let monitor = CodexAccountMonitor(
            executableURL: URL(filePath: "/tmp/codex"),
            transport: transport
        )
        let stream = try await monitor.start()
        var iterator = stream.makeAsyncIterator()
        let snapshotValue = await iterator.next()
        let snapshot = try XCTUnwrap(snapshotValue)
        XCTAssertEqual(snapshot.state, .signedOut)
        XCTAssertEqual(snapshot.accountLabel, "expired@example.test", "Email preserved from account/read")
        XCTAssertEqual(snapshot.lastAccount?.label, "expired@example.test")
        XCTAssertTrue(snapshot.canLogin)
        await monitor.stop()
    }

    func testCodexApiKeyAccountIgnoresTokenExpiryError() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-codex-apikey-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appending(path: "codex")
        try Data("""
        #!/bin/sh
        while IFS= read -r line; do
          id=$(echo "$line" | /usr/bin/python3 -c "import sys,json; print(json.loads(sys.stdin.read()).get('id',''))" 2>/dev/null || echo "")
          method=$(echo "$line" | /usr/bin/python3 -c "import sys,json; print(json.loads(sys.stdin.read()).get('method',''))" 2>/dev/null || echo "")
          case "$method" in
            initialize)
              printf '{"id":%s,"result":{}}\\n' "$id"
              ;;
            account/read)
              printf '{"id":%s,"result":{"account":{"email":"key@example.test","type":"apiKey","planType":"team"}}}\\n' "$id"
              ;;
            account/rateLimits/read)
              printf '{"id":%s,"error":{"code":-32000,"message":"Your access token could not be refreshed"}}\\n' "$id"
              ;;
            account/usage/read)
              printf '{"id":%s,"error":{"code":-32000,"message":"upstream timeout"}}\\n' "$id"
              ;;
            *)
              printf '{"id":%s,"result":{}}\\n' "$id"
              ;;
          esac
        done
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .codex))
        let snapshot = await HarnessAccountBroker().snapshot(for: descriptor, executableURL: executable)
        XCTAssertEqual(snapshot.state, .signedIn, "apiKey account stays signed in despite token-shaped error")
        XCTAssertEqual(snapshot.accountLabel, "key@example.test")
        XCTAssertEqual(snapshot.providerID, "openai")
    }

    func testCodexAccountMonitorTransientErrorKeepsSignedIn() async throws {
        let transport = FakeCodexAccountTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "account/read": [.object([
                "account": .object([
                    "email": .string("user@example.test"),
                    "planType": .string("pro")
                ])
            ])]
        ])
        await transport.setError(
            CodexRPCRequestFailure(requestID: 3, payload: .object([
                "message": .string("upstream timeout")
            ])),
            for: "account/rateLimits/read"
        )
        await transport.setError(
            CodexRPCRequestFailure(requestID: 4, payload: .object([
                "message": .string("upstream timeout")
            ])),
            for: "account/usage/read"
        )
        let monitor = CodexAccountMonitor(
            executableURL: URL(filePath: "/tmp/codex"),
            transport: transport
        )
        let stream = try await monitor.start()
        var iterator = stream.makeAsyncIterator()
        let snapshotValue = await iterator.next()
        let snapshot = try XCTUnwrap(snapshotValue)
        XCTAssertEqual(snapshot.state, .signedIn, "Transient errors do not sign out")
        XCTAssertEqual(snapshot.accountLabel, "user@example.test")
        await monitor.stop()
    }

    func testCodexAccountMonitorApiKeyIgnoresTokenExpiryError() async throws {
        let transport = FakeCodexAccountTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "account/read": [.object([
                "account": .object([
                    "email": .string("key@example.test"),
                    "type": .string("apiKey"),
                    "planType": .string("team")
                ])
            ])]
        ])
        await transport.setError(
            CodexRPCRequestFailure(requestID: 3, payload: .object([
                "message": .string("Your access token could not be refreshed")
            ])),
            for: "account/rateLimits/read"
        )
        await transport.setError(
            CodexRPCRequestFailure(requestID: 4, payload: .object([
                "message": .string("upstream timeout")
            ])),
            for: "account/usage/read"
        )
        let monitor = CodexAccountMonitor(
            executableURL: URL(filePath: "/tmp/codex"),
            transport: transport
        )
        let stream = try await monitor.start()
        var iterator = stream.makeAsyncIterator()
        let snapshotValue = await iterator.next()
        let snapshot = try XCTUnwrap(snapshotValue)
        XCTAssertEqual(snapshot.state, .signedIn, "apiKey account ignores token-shaped error")
        XCTAssertEqual(snapshot.accountLabel, "key@example.test")
        await monitor.stop()
    }

    func testCodexAccountMonitorSignedOutAccountSkipsQuotaCalls() async throws {
        let transport = FakeCodexAccountTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "account/read": [.object(["requiresOpenaiAuth": .bool(false)])]
        ])
        let monitor = CodexAccountMonitor(
            executableURL: URL(filePath: "/tmp/codex"),
            transport: transport
        )
        let stream = try await monitor.start()
        var iterator = stream.makeAsyncIterator()
        let snapshotValue = await iterator.next()
        let snapshot = try XCTUnwrap(snapshotValue)
        XCTAssertEqual(snapshot.state, .unknown, "Custom provider without sign-in stays .unknown")
        XCTAssertFalse(snapshot.canLogin)
        let methods = await transport.requestMethods
        XCTAssertFalse(methods.contains("account/rateLimits/read"), "No quota calls for unsigned account")
        XCTAssertFalse(methods.contains("account/usage/read"))
        await monitor.stop()
    }

    func testCodexUsageReadTokenExpiryProducesSignedOut() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-codex-usage-expired-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appending(path: "codex")
        try Data("""
        #!/bin/sh
        while IFS= read -r line; do
          id=$(echo "$line" | /usr/bin/python3 -c "import sys,json; print(json.loads(sys.stdin.read()).get('id',''))" 2>/dev/null || echo "")
          method=$(echo "$line" | /usr/bin/python3 -c "import sys,json; print(json.loads(sys.stdin.read()).get('method',''))" 2>/dev/null || echo "")
          case "$method" in
            initialize)
              printf '{"id":%s,"result":{}}\\n' "$id"
              ;;
            account/read)
              printf '{"id":%s,"result":{"account":{"email":"usage@example.test","planType":"pro"}}}\\n' "$id"
              ;;
            account/rateLimits/read)
              printf '{"id":%s,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":50}}}}\\n' "$id"
              ;;
            account/usage/read)
              printf '{"id":%s,"error":{"code":-32000,"message":"cached Login token is expired"}}\\n' "$id"
              ;;
            *)
              printf '{"id":%s,"result":{}}\\n' "$id"
              ;;
          esac
        done
        """.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .codex))
        let snapshot = await HarnessAccountBroker().snapshot(for: descriptor, executableURL: executable)
        XCTAssertEqual(snapshot.state, .signedOut, "Token expiry on account/usage/read also produces .signedOut")
        XCTAssertEqual(snapshot.accountLabel, "usage@example.test")
    }

    func testCodexResetsAreReadAndUsedUnderEachAccountsOwnLogin() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-usage-reset-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appending(path: "codex")
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "scripts/fixtures/codex-usage-reset.py")
        try Data(String(contentsOf: source, encoding: .utf8)
            .replacingOccurrences(of: "#!/usr/bin/env python3", with: "#!/usr/bin/python3").utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path())

        func account(_ name: String, plan: String, limits: JSONValue) throws -> ProviderConnection {
            let home = root.appending(path: name)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try JSONEncoder().encode(JSONValue.object(["planType": .string(plan), "userId": .string("user"),
                "workspaceId": .string(name)])).write(to: home.appending(path: "account.json"))
            try JSONEncoder().encode(limits).write(to: home.appending(path: "rate-limits.json"))
            return ProviderConnection(id: name, name: name, harness: .codex, providerID: nil,
                                      homePath: home.path(percentEncoded: false), credentialSelector: nil)
        }
        func credit(_ id: String, expiresAt: Int64, status: String = "available") -> JSONValue {
            .object(["id": .string(id), "resetType": .string("codexRateLimits"), "status": .string(status),
                     "grantedAt": .integer(1), "expiresAt": .integer(expiresAt), "title": .string("Full reset")])
        }
        func answer(_ value: JSONValue, for connection: ProviderConnection) throws {
            try JSONEncoder().encode(value).write(to: URL(filePath: connection.homePath!).appending(path: "consume.json"))
        }
        func requests(_ connection: ProviderConnection) throws -> [JSONValue] {
            let log = URL(filePath: connection.homePath!).appending(path: "consume-requests.jsonl")
            guard FileManager.default.fileExists(atPath: log.path()) else { return [] }
            return try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
                .map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
        }
        let weeklyCap = JSONValue.object(["limitId": .string("codex"),
            "primary": .object(["usedPercent": .integer(100), "windowDurationMins": .integer(10_080)])])
        let personal = try account("personal", plan: "pro", limits: .object([
            "rateLimits": weeklyCap,
            "rateLimitResetCredits": .object(["availableCount": .integer(2), "credits": .array([
                credit("later", expiresAt: 2_000_000_000), credit("sooner", expiresAt: 1_900_000_000),
                credit("spent", expiresAt: 1_800_000_000, status: "redeemed")
            ])])
        ]))
        let team = try account("team", plan: "team", limits: .object([
            "rateLimits": weeklyCap,
            "rateLimitResetCredits": .object(["availableCount": .integer(0), "credits": .array([])])
        ]))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests.UsageReset")))
        let selections = RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false, loadsPersistedSelections: false)
        selections.select(executable, for: .codex)
        let store = ProviderConnectionStore()
        let native = root.appending(path: "native")
        try FileManager.default.createDirectory(at: native, withIntermediateDirectories: true)
        store.codexEnvironmentManager = CodexEnvironmentManager(paths: .init(nativeHomeURL: native, yardletRootURL: root))
        try store.save(personal)
        try store.save(team)

        await store.check(defaultsOf: [], savedOf: [.codex], runtimeSelections: selections)
        let resets = try XCTUnwrap(store.snapshots["personal"]?.usageResets)
        XCTAssertEqual(resets.availableCount, 2)
        XCTAssertEqual(resets.resets.map(\.id), ["sooner", "later"], "Available resets, the one expiring first first")
        XCTAssertEqual(resets.next?.title, "Full reset")
        XCTAssertEqual(resets.purchaseURL, HarnessAccountBroker.codexResetPurchaseURL)
        XCTAssertEqual(resets.restores, ["codex:primary"], "A reset restores the general Codex limit")
        XCTAssertEqual(store.snapshots["team"]?.usageResets?.availableCount, 0)
        XCTAssertNil(store.snapshots["team"]?.usageResets?.purchaseURL, "A team plan is not sold an instant reset")
        XCTAssertTrue(MenuBarMenuProjection.usage(choices: store.choices(for: [.codex]))
            .contains { $0.detail.contains(UsageResetText.available(2)) })

        let choice = store.choice(for: .codex, connection: personal)
        await store.useUsageReset(choice, runtimeSelections: selections)
        XCTAssertEqual(store.usageResetStates["personal"], .answered(.reset, left: 1))
        XCTAssertEqual(store.snapshots["personal"]?.usageResets?.availableCount, 1, "The account is read again")
        let first = try requests(personal)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first.first?["creditId"]?.stringValue, "sooner")
        XCTAssertFalse(first.first?["idempotencyKey"]?.stringValue?.isEmpty ?? true)
        XCTAssertEqual(try requests(team), [], "Another account's App Server is not asked")

        try answer(.object(["outcome": .string("nothingToReset")]), for: personal)
        await store.useUsageReset(choice, runtimeSelections: selections)
        XCTAssertEqual(store.usageResetStates["personal"], .answered(.nothingToReset, left: 1))
        try answer(.object(["outcome": .string("noCredit")]), for: personal)
        await store.useUsageReset(choice, runtimeSelections: selections)
        XCTAssertEqual(store.usageResetStates["personal"], .answered(.noResets, left: 1))

        try answer(.object(["error": .object(["code": .integer(-32000), "message": .string("upstream timeout")])]),
                   for: personal)
        await store.useUsageReset(choice, runtimeSelections: selections)
        guard case .failed? = store.usageResetStates["personal"] else {
            return XCTFail("A use without an answer fails: \(String(describing: store.usageResetStates["personal"]))")
        }
        try answer(.object(["outcome": .string("alreadyRedeemed")]), for: personal)
        await store.useUsageReset(choice, runtimeSelections: selections)
        XCTAssertEqual(store.usageResetStates["personal"], .answered(.reset, left: 1))
        let keys = try requests(personal).compactMap { $0["idempotencyKey"]?.stringValue }
        XCTAssertEqual(keys.count, 5)
        XCTAssertEqual(Set(keys.prefix(3)).count, 3, "Each answered use is its own attempt")
        XCTAssertEqual(keys[3], keys[4], "The retry sends the unanswered attempt again")
        XCTAssertFalse(keys.prefix(3).contains(keys[3]))

        store.dismissUsageReset(for: choice)
        XCTAssertNil(store.usageResetStates["personal"])
        XCTAssertEqual(try requests(team), [])
    }

    func testPiUnavailableSnapshotUsesThePiDescriptorIdentity() async throws {
        let store = ProviderConnectionStore()
        let defaults = UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests.AccountBoundary"))!
        let selections = RuntimeSelectionStore(
            defaults: defaults,
            discoversRuntimes: false,
            loadsPersistedSelections: false
        )
        await store.check(savedOf: [], runtimeSelections: selections)

        XCTAssertEqual(store.defaultSnapshots[.pi]?.state, .unavailable)
        XCTAssertEqual(store.defaultSnapshots[.pi]?.id, "pi:openai-codex")
    }
}

private actor OpenedAddresses {
    private(set) var urls: [URL] = []
    func add(_ url: URL) { urls.append(url) }
}

private actor FakeCodexAccountTransport: CodexTransport {
    private var responses: [String: [JSONValue]]
    private var errors: [String: Error] = [:]
    private let stream: AsyncStream<CodexRawFrame>
    private let continuation: AsyncStream<CodexRawFrame>.Continuation
    private(set) var didStop = false
    private(set) var requestMethods: [String] = []
    private(set) var requests: [CodexRPCRequest] = []

    init(responses: [String: [JSONValue]]) {
        self.responses = responses
        let pair = AsyncStream<CodexRawFrame>.makeStream()
        stream = pair.stream
        continuation = pair.continuation
    }

    func start() async throws {}

    func request(_ request: CodexRPCRequest) async throws -> CodexRPCIncomingMessage {
        requestMethods.append(request.method)
        requests.append(request)
        if let error = errors[request.method] {
            throw error
        }
        guard var values = responses[request.method], !values.isEmpty else {
            throw HarnessAdapterError.invalidProviderEvent(
                "Missing fake response for \(request.method)"
            )
        }
        let result = values.removeFirst()
        responses[request.method] = values
        return CodexRPCIncomingMessage(
            id: request.id,
            method: nil,
            params: nil,
            result: result,
            error: nil,
            emittedAtMs: nil
        )
    }

    func sendResponse(_ response: CodexRPCResponse) async throws {}
    func sendErrorResponse(_ response: CodexRPCErrorResponse) async throws {}
    func notifications() async -> AsyncStream<CodexRawFrame> { stream }

    func stop() async {
        didStop = true
        continuation.finish()
    }

    func setError(_ error: Error, for method: String) {
        errors[method] = error
    }

    func emit(method: String, params: JSONValue) {
        continuation.yield(CodexRawFrame(
            message: CodexRPCIncomingMessage(
                id: nil,
                method: method,
                params: params,
                result: nil,
                error: nil,
                emittedAtMs: nil
            ),
            data: Data()
        ))
    }
}
