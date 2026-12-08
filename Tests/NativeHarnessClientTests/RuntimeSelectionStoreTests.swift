import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class RuntimeSelectionStoreTests: XCTestCase {
    func testMuseAcceptsExplicitOfficialExecutableName() {
        XCTAssertTrue(
            RuntimeSelectionStore.isCompatibleRuntime(
                URL(filePath: "/tmp/muse"),
                for: .museCode
            )
        )
    }

    func testGrokBuildLooksInItsInstallerFolderAndCursorAgentRefusesTheGrokBinary() throws {
        let home = URL(filePath: "/tmp/home", directoryHint: .isDirectory)
        XCTAssertEqual(Array(RuntimeSelectionStore.candidates(for: .grokBuild, home: home).prefix(2)).map { $0.path(percentEncoded: false) },
                       ["/tmp/home/.grok/bin/grok", "/tmp/home/.local/bin/grok"])
        XCTAssertEqual(HarnessCatalog.descriptor(for: .grokBuild)?.websiteURL.absoluteString, "https://docs.grok.com/build")

        let root = FileManager.default.temporaryDirectory.appending(path: "nhc-cursor-grok-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let downloads = root.appending(path: ".grok/downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let grok = downloads.appending(path: "grok-1.0.106-macos-aarch64")
        XCTAssertTrue(FileManager.default.createFile(atPath: grok.path(percentEncoded: false), contents: Data(),
                                                     attributes: [.posixPermissions: 0o755]))
        let cursorAlias = root.appending(path: "cursor-agent")
        try FileManager.default.createSymbolicLink(at: cursorAlias, withDestinationURL: grok)
        XCTAssertEqual(RuntimeSelectionStore.installs([cursorAlias], for: .cursorAgent), [])
        XCTAssertEqual(RuntimeSelectionStore.installs([cursorAlias], for: .grokBuild).count, 1)
        XCTAssertFalse(RuntimeSelectionStore.isCompatibleRuntime(cursorAlias, for: .cursorAgent))
        XCTAssertFalse(RuntimeSelectionStore.isCompatibleRuntime(root.appending(path: "grok"), for: .cursorAgent))
        XCTAssertTrue(RuntimeSelectionStore.isCompatibleRuntime(root.appending(path: "cursor-agent-real"), for: .cursorAgent))
        XCTAssertTrue(RuntimeSelectionStore.isCompatibleRuntime(cursorAlias, for: .grokBuild))
    }

    func testConnectedDescriptorsContainOnlyExecutableSelections() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appending(path: "nhc-connected-runtimes-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let codex = root.appending(path: "codex")
        let claude = root.appending(path: "claude")
        for executable in [codex, claude] {
            XCTAssertTrue(fileManager.createFile(atPath: executable.path, contents: Data()))
            try fileManager.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: executable.path
            )
        }

        let defaults = try XCTUnwrap(
            UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests"))
        )
        let store = RuntimeSelectionStore(
            defaults: defaults,
            discoversRuntimes: false,
            loadsPersistedSelections: false
        )
        store.select(codex, for: .codex)
        store.select(claude, for: .claudeCode)

        XCTAssertEqual(store.connectedDescriptors.map(\.id), [.codex, .claudeCode])
    }

    func testDeletedSelectedRuntimeCannotRemainAvailable() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appending(path: "nhc-missing-runtime-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fileManager.removeItem(at: root) }

        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appending(path: "pi")
        XCTAssertTrue(fileManager.createFile(atPath: executable.path, contents: Data()))
        try fileManager.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executable.path
        )

        let defaults = try XCTUnwrap(
            UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests"))
        )
        let store = RuntimeSelectionStore(defaults: defaults, lookAgainInterval: .milliseconds(50))
        store.select(executable, for: .pi)
        XCTAssertEqual(store.selectedURL(for: .pi), executable.standardizedFileURL)
        XCTAssertEqual(store.knownURL(for: .pi), executable.standardizedFileURL)

        try fileManager.removeItem(at: executable)

        XCTAssertEqual(store.knownURL(for: .pi), executable.standardizedFileURL)
        try await waitUntil { store.knownURL(for: .pi) == nil }
        XCTAssertFalse(store.connectedDescriptors.contains { $0.id == .pi })

        XCTAssertTrue(fileManager.createFile(atPath: executable.path, contents: Data()))
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        XCTAssertEqual(store.selectedURL(for: .pi), executable.standardizedFileURL)
        XCTAssertEqual(store.knownURL(for: .pi), executable.standardizedFileURL)
        try fileManager.removeItem(at: executable)
        XCTAssertNil(store.selectedURL(for: .pi))
        XCTAssertNil(store.knownURL(for: .pi))
    }

    func testAntigravityRejectsLegacyIDELauncherAndAcceptsOfficialAgyCLI() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appending(path: "nhc-antigravity-runtime-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fileManager.removeItem(at: root) }

        let legacy = root
            .appending(path: ".antigravity/antigravity/bin", directoryHint: .isDirectory)
            .appending(path: "antigravity")
        let agy = root.appending(path: "agy")
        try fileManager.createDirectory(
            at: legacy.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        for executable in [legacy, agy] {
            XCTAssertTrue(fileManager.createFile(atPath: executable.path, contents: Data()))
            try fileManager.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: executable.path
            )
        }

        let defaults = try XCTUnwrap(
            UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests"))
        )
        defaults.set(
            legacy.path,
            forKey: "runtime.antigravity-cli.executablePath"
        )
        let store = RuntimeSelectionStore(
            defaults: defaults,
            discoversRuntimes: false,
            loadsPersistedSelections: true
        )

        XCTAssertNil(store.selectedURL(for: .antigravityCLI))
        XCTAssertNil(defaults.string(forKey: "runtime.antigravity-cli.executablePath"))
        XCTAssertFalse(RuntimeSelectionStore.isCompatibleRuntime(legacy, for: .antigravityCLI))
        XCTAssertTrue(RuntimeSelectionStore.isCompatibleRuntime(agy, for: .antigravityCLI))

        store.select(agy, for: .antigravityCLI)
        XCTAssertEqual(store.selectedURL(for: .antigravityCLI), agy.standardizedFileURL)
        store.select(legacy, for: .antigravityCLI)
        XCTAssertEqual(store.selectedURL(for: .antigravityCLI), agy.standardizedFileURL)
    }

    func testRemovedHarnessRuntimeChoiceIsForgotten() throws {
        let defaults = try XCTUnwrap(
            UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests"))
        )
        defaults.set("/tmp/gjc", forKey: "runtime.gajae-code.executablePath")
        defaults.set("/usr/bin/true", forKey: "runtime.pi.executablePath")
        let store = RuntimeSelectionStore(
            defaults: defaults,
            discoversRuntimes: false,
            loadsPersistedSelections: true
        )

        XCTAssertNil(defaults.string(forKey: "runtime.gajae-code.executablePath"))
        XCTAssertEqual(defaults.string(forKey: "runtime.pi.executablePath"), "/usr/bin/true")
        XCTAssertEqual(store.selectedURL(for: .pi), URL(filePath: "/usr/bin/true"))
    }

    func testAHarnessWithNoChosenRuntimeUsesItsNewestInstall() async throws {
        let root = try temporaryFolder("nhc-newest-runtime")
        let homebrew = try versionScript(root.appending(path: "opt/homebrew/bin/codex"), "codex-cli 0.163.0")
        let chatGPT = try versionScript(root.appending(path: "ChatGPT.app/Contents/Resources/codex-cli/bin/codex"),
                                        "codex-cli 0.164.0-alpha.11.1")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests")))
        let reads = ReadLog()
        func store() -> RuntimeSelectionStore {
            RuntimeSelectionStore(defaults: defaults, candidates: { $0 == .codex ? [homebrew, chatGPT] : [] },
                versions: RuntimeVersionCache(defaults: defaults) { url in
                    reads.add(url)
                    return await RuntimeVersionCache.readVersion(url)
                })
        }

        let first = store()
        XCTAssertEqual(first.selectedURL(for: .codex), homebrew.standardizedFileURL)
        await first.findNewest()
        XCTAssertEqual(first.selectedURL(for: .codex), chatGPT.standardizedFileURL)
        XCTAssertEqual(reads.count, 2)
        XCTAssertNil(first.newerInstalls[.codex])
        XCTAssertNil(defaults.string(forKey: "runtime.codex.executablePath"))

        let next = store()
        XCTAssertEqual(next.selectedURL(for: .codex), chatGPT.standardizedFileURL)
        await next.findNewest()
        XCTAssertEqual(reads.count, 2)

        try versionScript(homebrew, "codex-cli 0.170.12")
        await next.findNewest()
        XCTAssertEqual(next.selectedURL(for: .codex), homebrew.standardizedFileURL)
        XCTAssertEqual(reads.urls.dropFirst(2), [homebrew.standardizedFileURL])
    }

    func testAChosenRuntimeStaysAndANewerInstallIsOffered() async throws {
        let root = try temporaryFolder("nhc-chosen-runtime")
        let local = try versionScript(root.appending(path: ".local/bin/codex"), "codex-cli 0.150.0")
        let homebrew = try versionScript(root.appending(path: "opt/homebrew/bin/codex"), "codex-cli 0.163.0")
        let chatGPT = try versionScript(root.appending(path: "ChatGPT.app/Contents/Resources/codex-cli/bin/codex"),
                                        "codex-cli 0.164.0-alpha.11.1")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests")))
        defaults.set(homebrew.path(percentEncoded: false), forKey: "runtime.codex.executablePath")
        let store = RuntimeSelectionStore(defaults: defaults, candidates: { $0 == .codex ? [local, homebrew, chatGPT] : [] },
                                          versions: RuntimeVersionCache(defaults: defaults))

        await store.findNewest()
        XCTAssertEqual(store.selectedURL(for: .codex), homebrew.standardizedFileURL)
        XCTAssertEqual(store.newerInstalls[.codex],
                       RuntimeSelectionStore.Install(url: chatGPT.standardizedFileURL, version: "0.164.0-alpha.11.1"))
        XCTAssertEqual(defaults.string(forKey: "runtime.codex.executablePath"), homebrew.path(percentEncoded: false))

        store.useNewest(for: .codex)
        XCTAssertEqual(store.selectedURL(for: .codex), chatGPT.standardizedFileURL)
        XCTAssertNil(store.newerInstalls[.codex])
        XCTAssertNil(defaults.string(forKey: "runtime.codex.executablePath"))
    }

    func testCodexCandidatesListUserManagedInstallsBeforeChatGPTBundle() throws {
        let home = FileManager.default.temporaryDirectory
            .appending(path: "nhc-codex-candidates-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let nvm = home.appending(path: ".nvm/versions/node", directoryHint: .isDirectory)
        for version in ["v9.11.2", "v22.11.0"] {
            try FileManager.default.createDirectory(at: nvm.appending(path: "\(version)/bin"), withIntermediateDirectories: true)
        }
        let candidates = RuntimeSelectionStore.codexCandidates(
            home: home,
            searchPath: "/custom/bin:/usr/bin"
        ).map { $0.path(percentEncoded: false) }

        let expected = [
            home.appending(path: ".local/bin/codex"),
            home.appending(path: ".volta/bin/codex"),
            home.appending(path: "Library/pnpm/codex"),
            URL(filePath: "/opt/homebrew/bin/codex"),
            URL(filePath: "/usr/local/bin/codex"),
            nvm.appending(path: "v22.11.0/bin/codex"),
            nvm.appending(path: "v9.11.2/bin/codex"),
            URL(filePath: "/custom/bin/codex"),
            URL(filePath: "/usr/bin/codex"),
            URL(filePath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"),
            URL(filePath: "/Applications/ChatGPT.app/Contents/Resources/codex")
        ].map { $0.path(percentEncoded: false) }
        XCTAssertEqual(candidates.filter(expected.contains), expected)
        XCTAssertEqual(Array(candidates.suffix(2)), Array(expected.suffix(2)))
        XCTAssertEqual(candidates.filter { $0 == "/usr/bin/codex" }.count, 1, "a folder in PATH and in the list is looked in once")
    }

    func testClaudeDesktopCandidatesPreferNewestExecutableVersion() throws {
        let fileManager = FileManager.default
        let home = fileManager.temporaryDirectory
            .appending(path: "nhc-runtime-selection-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? fileManager.removeItem(at: home) }

        for version in ["2.1.99", "2.1.227", "2.1.195"] {
            let executable = home
                .appending(path: "Library", directoryHint: .isDirectory)
                .appending(path: "Application Support", directoryHint: .isDirectory)
                .appending(path: "Claude", directoryHint: .isDirectory)
                .appending(path: "claude-code", directoryHint: .isDirectory)
                .appending(path: version, directoryHint: .isDirectory)
                .appending(path: "claude.app", directoryHint: .isDirectory)
                .appending(path: "Contents", directoryHint: .isDirectory)
                .appending(path: "MacOS", directoryHint: .isDirectory)
                .appending(path: "claude")
            try fileManager.createDirectory(
                at: executable.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            XCTAssertTrue(
                fileManager.createFile(
                    atPath: executable.path(percentEncoded: false),
                    contents: Data()
                )
            )
            try fileManager.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: executable.path(percentEncoded: false)
            )
        }

        let candidates = RuntimeSelectionStore.claudeDesktopCandidates(
            home: home,
            fileManager: fileManager
        )

        XCTAssertEqual(
            candidates.map { $0.pathComponents.dropLast(4).last },
            ["2.1.227", "2.1.195", "2.1.99"]
        )
    }

    func testAnEarlierScanThatEndsLateKeepsTheLaterScansInstalls() async throws {
        let root = try temporaryFolder("nhc-late-scan")
        let first = try versionScript(root.appending(path: "a/claude"), "2.1.80")
        let second = try versionScript(root.appending(path: "b/claude"), "2.1.90")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests")))
        defaults.set(first.path(percentEncoded: false), forKey: "runtime.claude-code.executablePath")
        let scans = HeldScan(first)
        let store = RuntimeSelectionStore(defaults: defaults, candidates: { scans.urls(for: $0) },
                                          versions: RuntimeVersionCache(defaults: defaults))

        XCTAssertEqual(store.discoveredInstalls(for: .claudeCode), [])
        try await waitUntil { scans.isHolding }
        scans.add(second)
        await store.findNewest()
        let both = [first, second].map(\.standardizedFileURL)
        XCTAssertEqual(store.discoveredInstalls(for: .claudeCode), both)

        scans.release()
        try await waitUntil { scans.wasReleased }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(store.discoveredInstalls(for: .claudeCode), both)
        XCTAssertEqual(scans.count, 2)
    }

    private func temporaryFolder(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    @discardableResult
    private func versionScript(_ url: URL, _ version: String) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho '\(version)'\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        return url
    }
}

private final class ReadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [URL] = []

    func add(_ url: URL) { lock.withLock { all.append(url.standardizedFileURL) } }
    var urls: [URL] { lock.withLock { all } }
    var count: Int { urls.count }
}

private final class HeldScan: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var claude: [URL]
    private var calls = 0
    private var holding = false
    private var released = false

    init(_ url: URL) { claude = [url] }
    func add(_ url: URL) { lock.withLock { claude.append(url) } }
    var isHolding: Bool { lock.withLock { holding } }
    var wasReleased: Bool { lock.withLock { released } }
    var count: Int { lock.withLock { calls } }

    func release() { gate.signal() }

    func urls(for harness: HarnessKind) -> [URL] {
        guard harness == .claudeCode else { return [] }
        let (call, urls) = lock.withLock {
            calls += 1
            return (calls, claude)
        }
        guard call == 1 else { return urls }
        lock.withLock { holding = true }
        gate.wait()
        lock.withLock { released = true }
        return urls
    }
}
