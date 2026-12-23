import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class HarnessInstallTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-harness-install-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testEachCurrentHarnessHasAnOfficialStaticInstallCommand() throws {
        let safe = try NSRegularExpression(pattern: #"^[A-Za-z0-9@/._:~-]+$"#)
        let windows = ExecutableLookup.windows()
        for (descriptor, lookup) in HarnessCatalog.builtIns.flatMap({ [($0, ExecutableLookup.posix), ($0, windows)] }) {
            let recipes = CLIInstallCatalog.recipes(for: descriptor.id, lookup: lookup)
            if descriptor.isLegacy || (lookup.isWindows && descriptor.id == .openCode) {
                XCTAssertEqual(recipes, [], descriptor.displayName)
                continue
            }
            XCTAssertFalse(recipes.isEmpty, descriptor.displayName)
            for recipe in recipes {
                let words: [String]
                XCTAssertEqual(["powershell", "winget"].contains(recipe.tool), lookup.isWindows, descriptor.displayName)
                switch recipe {
                case let .powerShell(url):
                    XCTAssertEqual(url.scheme, "https", descriptor.displayName)
                    XCTAssertEqual(url.pathExtension, "ps1", descriptor.displayName)
                    XCTAssertEqual(recipe.commandText, "irm \(url.absoluteString) | iex")
                    XCTAssertEqual(recipe.arguments.last, recipe.commandText)
                    words = [url.absoluteString]
                case let .winget(id):
                    XCTAssertEqual(recipe.commandText, "winget install --exact --id \(id) --source winget")
                    words = [id]
                case let .script(url, shell):
                    XCTAssertEqual(url.scheme, "https", descriptor.displayName)
                    XCTAssertEqual(recipe.arguments, ["-c", "set -o pipefail; " + recipe.commandText])
                    XCTAssertEqual(recipe.commandText, "curl -fsSL \(url.absoluteString) | \(shell.rawValue)")
                    words = [url.absoluteString]
                case let .homebrewCask(token):
                    XCTAssertEqual(recipe.arguments, ["install", "--cask", token])
                    words = [token]
                case let .homebrewFormula(name):
                    XCTAssertEqual(recipe.arguments, ["install", name])
                    words = [name]
                }
                for word in words {
                    XCTAssertNotNil(safe.firstMatch(in: word, range: NSRange(word.startIndex..., in: word)),
                                    "\(descriptor.displayName) has a shell character in \(word)")
                }
            }
        }
    }

    func testInstallOptionsFollowTheToolsOnThisMac() {
        let brew = URL(filePath: "/opt/homebrew/bin/brew")
        let curl = URL(filePath: "/usr/bin/curl")
        let bash = URL(filePath: "/bin/bash")
        let all: (String) -> URL? = { ["brew": brew, "curl": curl, "bash": bash][$0] }
        let withoutBrew: (String) -> URL? = { ["curl": curl, "bash": bash][$0] }

        let codex = CLIInstallCatalog.options(for: .codex, tool: all)
        XCTAssertEqual(codex.map(\.commandText),
                       ["brew install --cask codex", "curl -fsSL https://chatgpt.com/codex/install.sh | sh"])
        XCTAssertEqual(codex.map(\.executableURL), [brew, bash])
        XCTAssertEqual(codex[0].command.operation, .install)
        XCTAssertEqual(codex[0].command.interaction, .terminalRequired)

        XCTAssertEqual(CLIInstallCatalog.options(for: .codex, tool: withoutBrew).map(\.executableURL), [bash])
        XCTAssertEqual(CLIInstallCatalog.options(for: .museCode, tool: all).map(\.title), [L10n.string("Official installer")])
        XCTAssertEqual(CLIInstallCatalog.options(for: .grokBuild, tool: { $0 == "brew" ? brew : nil }), [])
        XCTAssertEqual(CLIInstallCatalog.options(for: .cursorAgent, tool: all), [])
    }

    func testInstallOptionsFollowTheToolsOnAWindowsPC() throws {
        let windows = ExecutableLookup.windows(pathExtensions: ".COM;.EXE;.BAT;.CMD")
        let system = root.appending(path: "Windows"), local = root.appending(path: "Local")
        let environment = ["SystemRoot": system.path(percentEncoded: false), "LocalAppData": local.path(percentEncoded: false)]
        let tool: (String) -> URL? = {
            CLIInstallCatalog.windowsTool(named: $0, environment: environment, lookup: windows)
        }
        XCTAssertEqual(CLIInstallCatalog.options(for: .claudeCode, lookup: windows, tool: tool), [])

        let powerShell = system.appending(path: "System32/WindowsPowerShell/v1.0/powershell.exe")
        let winget = local.appending(path: "Microsoft/WindowsApps/winget.exe")
        for program in [powerShell, winget] {
            try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: program)
        }
        let claude = CLIInstallCatalog.options(for: .claudeCode, lookup: windows, tool: tool)
        XCTAssertEqual(claude.map(\.commandText), ["irm https://claude.ai/install.ps1 | iex",
                                                   "winget install --exact --id Anthropic.ClaudeCode --source winget"])
        XCTAssertEqual(claude.map(\.executableURL.lastPathComponent), ["powershell.exe", "winget.exe"])
        XCTAssertEqual(claude.map(\.title), [L10n.string("Official installer"), "WinGet"])
        XCTAssertEqual(CLIInstallCatalog.options(for: .codex, lookup: windows, tool: tool).map(\.commandText),
                       ["irm https://chatgpt.com/codex/install.ps1 | iex"])
        XCTAssertEqual(CLIInstallCatalog.options(for: .openCode, lookup: windows, tool: tool), [])
    }

    func testTheHarnessListAndDetailOfferInstallOnlyWhereItCan() async throws {
        let directory = try WindowlessRender.directory("harness-install-qa")
        let size = NSSize(width: 780, height: 620)
        for appearance in WindowlessRender.Appearance.allCases {
            for (name, selected) in [("list", HarnessKind?.none), ("detail", HarnessKind.kimiCode)] {
                let (model, runtimes, store) = try fixture(candidates: [:])
                let host = WindowlessRender.Host(content(model: model, runtimes: runtimes, store: store, selected: selected)
                    .environment(\.colorScheme, appearance.colorScheme), size: size, appearance: appearance)
                defer { host.close() }
                let install = L10n.format("Install %@", selected == nil ? "Codex" : "Kimi Code")
                await host.settle { host.accessibilityElements().contains { $0.label == install } }
                if selected == nil {
                    let labels = host.accessibilityElements().map(\.label)
                    XCTAssertFalse(labels.contains(L10n.format("Install %@", "Cursor Agent")), labels.description)
                }
                try WindowlessRender.writePNG(try host.capture().bitmap,
                    to: directory.appending(path: "\(name)-\(appearance.suffix).png"))
            }

            let options = CLIInstallCatalog.options(for: .claudeCode) { name in
                ["brew": URL(filePath: "/opt/homebrew/bin/brew"), "curl": URL(filePath: "/usr/bin/curl"),
                 "bash": URL(filePath: "/bin/bash")][name]
            }
            let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .claudeCode))
            let sheet = HarnessInstallSheet(request: .init(descriptor: descriptor, options: options),
                                            onInstall: { _ in }, onCancel: {})
                .background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
            let capture = try WindowlessRender.hosted(sheet, size: NSSize(width: 520, height: 250), appearance: appearance)
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4))
            try WindowlessRender.writePNG(capture.bitmap, to: directory.appending(path: "sheet-\(appearance.suffix).png"))
        }
    }

    func testAFinishedInstallFindsTheNewRuntimeAndOffersSignIn() async throws {
        let directory = try WindowlessRender.directory("harness-install-qa")
        let installed = root.appending(path: "bin/kimi")
        let size = NSSize(width: 780, height: 620)
        for appearance in WindowlessRender.Appearance.allCases {
            try? FileManager.default.removeItem(at: installed)
            let (model, runtimes, store) = try fixture(candidates: [.kimiCode: [installed]])
            let removed = root.appending(path: "old/kimi")
            try FileManager.default.createDirectory(at: removed.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: removed.path, contents: Data("#!/bin/sh\n".utf8),
                                           attributes: [.posixPermissions: 0o755])
            runtimes.select(removed, for: .kimiCode)
            try FileManager.default.removeItem(at: removed)
            XCTAssertTrue(runtimes.isChosen(.kimiCode))
            XCTAssertNil(runtimes.selectedURL(for: .kimiCode))
            let host = WindowlessRender.Host(content(model: model, runtimes: runtimes, store: store, selected: .kimiCode)
                .environment(\.colorScheme, appearance.colorScheme), size: size, appearance: appearance)
            defer { host.close() }
            host.settle()

            let script = "printf 'Installing Kimi Code\\n'; mkdir -p '\(installed.deletingLastPathComponent().path)'"
                + " && printf '#!/bin/sh\\nexit 0\\n' > '\(installed.path)' && chmod +x '\(installed.path)'"
            model.install(CLIInstallOption(harness: .kimiCode, recipe: .script(URL(string: "https://example.test/install.sh")!,
                shell: .bash), executableURL: URL(filePath: "/bin/sh"), arguments: ["-c", script]),
                runtimeSelections: runtimes)
            await host.settle { model.loginController.phase == .completed }
            XCTAssertEqual(runtimes.selectedURL(for: .kimiCode), installed.standardizedFileURL)
            let signIn = AccountConnectionPresentation.connectAction(for: .kimiCode)
            await host.settle {
                let labels = host.accessibilityElements(visibleOnly: true).flatMap { [$0.label, $0.value] }
                return labels.contains(L10n.string("Installed")) && labels.contains(signIn)
            }
            try WindowlessRender.writePNG(try host.capture().bitmap,
                to: directory.appending(path: "installed-\(appearance.suffix).png"))

            model.install(CLIInstallOption(harness: .kimiCode, recipe: .homebrewCask("kimi"),
                executableURL: URL(filePath: "/bin/sh"), arguments: ["-c", "printf 'Error: no such cask\\n'; exit 1"]),
                runtimeSelections: runtimes)
            await host.settle {
                let labels = host.accessibilityElements(visibleOnly: true).flatMap { [$0.label, $0.value] }
                return labels.contains(L10n.string("Installation could not be completed"))
                    && labels.contains(L10n.string("Installation guide"))
            }
            try WindowlessRender.writePNG(try host.capture().bitmap,
                to: directory.appending(path: "failed-\(appearance.suffix).png"))
            model.closeConsole()
        }
    }

    private func fixture(candidates: [HarnessKind: [URL]]) throws
        -> (AccountCenterModel, RuntimeSelectionStore, ProviderConnectionStore) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("HarnessInstallTests")))
        let runtimes = RuntimeSelectionStore(defaults: defaults, loadsPersistedSelections: false,
                                             candidates: { candidates[$0] ?? [] })
        let store = ProviderConnectionStore()
        store.usesFixtureSnapshots = true
        return (AccountCenterModel(connections: store), runtimes, store)
    }

    private func content(model: AccountCenterModel, runtimes: RuntimeSelectionStore, store: ProviderConnectionStore,
                         selected: HarnessKind?) -> some View {
        ConnectionCenterContent(tab: .harnesses, model: model, runtimeSelections: runtimes, connections: store,
            initialHarness: nil, addingAccount: .constant(false), setupExpanded: .constant(false), isFixture: true,
            initialSelectedHarness: selected, showsInitialConnectionDetails: selected != nil, onFinish: {})
            .frame(width: 780, height: 620)
            .background(ParityTheme.canvas)
    }
}
