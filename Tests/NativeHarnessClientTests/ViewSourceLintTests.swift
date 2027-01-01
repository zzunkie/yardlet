import Foundation
import XCTest

final class ViewSourceLintTests: XCTestCase {
    func testEveryProminentButtonTakesTheAccent() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files where file.lastPathComponent != "ParityDesignSystem.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains(".buttonStyle(.borderedProminent)"),
                           "\(file.lastPathComponent) uses a prominent button without the accent")
        }
    }

    func testTextTakesTheSecondaryTextStylesRatherThanTheHierarchicalOnes() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.path.contains("/WinUI/") }
        let hierarchical = #"(?<![\w.])\.(secondary|tertiary)\b"#
        let banned = try NSRegularExpression(pattern: [
            #"\.foreground(Style|Color)\(.*"# + hierarchical,
            #"AnyShapeStyle\("# + hierarchical,
            #"\bColor\.secondary\b"#,
            #":\s*Color\??\s*=\s*"# + hierarchical,
        ].joined(separator: "|"))
        let tokens = try NSRegularExpression(pattern: #"before: \.secondary\)|static var (secondary|tertiary)Text\b|AnyShapeStyle\(ParityTheme\.text2\) : AnyShapeStyle\(\.(secondary|tertiary)\)"#)
        var found: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("import SwiftUI") else { continue }
            for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                if banned.firstMatch(in: line, range: range) != nil, tokens.firstMatch(in: line, range: range) == nil {
                    found.append("\(file.lastPathComponent):\(index + 1)")
                }
            }
        }
        XCTAssertGreaterThan(files.count, 100)
        XCTAssertEqual(found, [], "Use .secondaryText, .tertiaryText or ParityTheme.text2, which read at 4.5:1 in the next design")
    }

    func testSignalTextTakesTheDesignTintsRatherThanTheSystemColors() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let skipped: Set<String> = ["ThemeContrast.swift", "ConversationFindBar.swift"]
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && !$0.path.contains("/WinUI/") && !skipped.contains($0.lastPathComponent) }
        let banned = try NSRegularExpression(pattern: #"(?<![\w.])(SwiftUI\.)?(Color)?\.(orange|red|green)\b"#)
        let surface = try NSRegularExpression(pattern: #"\.(fill|background|stroke|strokeBorder)\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)"#)
        let allowed = try NSRegularExpression(pattern: [
            #"^\s*case\s+\.(orange|red|green)\s*[:,]"#,
            #"\[Color\]\s*=\s*\["#,
            #"before: "#,
        ].joined(separator: "|"))
        var found: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard text.contains("import SwiftUI") else { continue }
            for (index, whole) in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).enumerated() {
                let line = surface.stringByReplacingMatches(in: whole, range: NSRange(whole.startIndex..., in: whole), withTemplate: "")
                let range = NSRange(line.startIndex..., in: line)
                if banned.firstMatch(in: line, range: range) != nil, allowed.firstMatch(in: line, range: range) == nil {
                    found.append("\(file.lastPathComponent):\(index + 1)")
                }
            }
        }
        XCTAssertGreaterThan(files.count, 100)
        XCTAssertEqual(found, [], "Use .warningTint, .badTint or .successTint, which read at 4.5:1 in the next design")
    }

    func testViewPreferenceKeysHaveNoDots() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let declaration = try NSRegularExpression(pattern: #"^\s*(?:\w+\s+)*(?:enum|struct|class|extension)\s+(\w+)"#)
        let constant = try NSRegularExpression(pattern: #"static\s+let\s+(\w+)(?:\s*:\s*String)?\s*=\s*"([^"]*)""#)
        let use = try NSRegularExpression(pattern: #"@AppStorage\((?:"([^"]*)"|(\w+\.\w+))"#)
        var keys: [String: String] = [:]
        var uses: [String] = []
        for file in files {
            var owners: [(name: String, depth: Int)] = []
            var depth = 0
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init) {
                let range = NSRange(line.startIndex..., in: line)
                let part = { (match: NSTextCheckingResult, index: Int) in
                    Range(match.range(at: index), in: line).map { String(line[$0]) }
                }
                if let match = declaration.firstMatch(in: line, range: range), let name = part(match, 1) {
                    owners.append((name, depth))
                }
                if let owner = owners.last, let match = constant.firstMatch(in: line, range: range),
                   let name = part(match, 1), let value = part(match, 2) {
                    keys["\(owner.name).\(name)"] = value
                }
                depth += line.count { $0 == "{" } - line.count { $0 == "}" }
                while let owner = owners.last, depth <= owner.depth, line.contains("}") { owners.removeLast() }
                for match in use.matches(in: line, range: range) {
                    if let literal = part(match, 1) {
                        XCTAssertFalse(literal.contains("."), "@AppStorage(\"\(literal)\") has a dot")
                    } else if let reference = part(match, 2) {
                        uses.append(reference)
                    }
                }
            }
        }
        let resolved = uses.compactMap { reference in keys[reference].map { (reference, $0) } }
        for (reference, key) in resolved {
            XCTAssertFalse(key.contains("."), "\(reference) is \"\(key)\": a key a view reads has no dots")
        }
        XCTAssertGreaterThan(resolved.count, 30)
    }

    func testOnlyTheFloatingSurfaceDrawsGlass() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let glass = #"\.glassEffect\w*\(|\bGlassEffectContainer\b|\.buttonStyle\(\.glass\w*"#
        var calls: [String: Int] = [:]
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let count = text.split(separator: "\n").count { $0.range(of: glass, options: .regularExpression) != nil }
            if count > 0 { calls[file.lastPathComponent] = count }
        }
        XCTAssertEqual(calls, ["DesignGlass.swift": 1],
                       "Use designFloating or DesignGlassBar, which draw a solid surface without glass")
    }

    func testSheetsTakeEscapeAndReturnFromTheSharedShortcuts() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files where file.lastPathComponent != "MacShortcut.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for action in [".keyboardShortcut(.cancelAction)", ".keyboardShortcut(.defaultAction)"] {
                XCTAssertFalse(text.contains(action), "\(file.lastPathComponent) uses \(action)")
            }
        }
    }

    func testTheWindowAsksOneQuestionForScreensShownInPlaceOfATask() throws {
        let file = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient/Views/MainWindow.swift")
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("schedulesWindow.isShowing") }
        let allowed = [
            "layout: !schedulesWindow.isShowing && !isShowingArchivedTasks",
            "schedulesWindow.isShowing = true",
            "guard schedulesWindow.isShowing else { return }",
            "schedulesWindow.isShowing = false",
            "private var showsScreenStandIn: Bool { schedulesWindow.isShowing || showsBot }",
            "if showsSidebar, schedulesWindow.isShowing {",
            "} else if schedulesWindow.isShowing {",
            "if showsSidebar, !schedulesWindow.isShowing, !isShowingArchivedTasks {"
        ]
        XCTAssertFalse(lines.isEmpty)
        for line in lines {
            XCTAssertTrue(allowed.contains(line), "MainWindow asks about the schedules alone; use showsScreenStandIn: \(line)")
        }
    }

    func testViewsDoNotMakeTheAgentToolServiceBeforeItsLaunchReadEnds() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        let storedProperty = try NSRegularExpression(pattern: #"^\s*(@\w+\s+)*(private\s+)?var\s+\w+\s*=\s*MacAgentToolService\.shared"#)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.split(separator: "\n").map(String.init) {
                let range = NSRange(line.startIndex..., in: line)
                XCTAssertNil(storedProperty.firstMatch(in: line, range: range),
                             "\(file.lastPathComponent) makes the agent tool service when a view is made: \(line)")
                XCTAssertFalse(line.contains(".modifier(") && line.contains("MacAgentToolService.shared"),
                               "\(file.lastPathComponent) makes the agent tool service in a view body: \(line)")
                XCTAssertNil(line.range(of: #"controller\.vault\b"#, options: .regularExpression),
                               "\(file.lastPathComponent) reaches the vault before the launch read ends: \(line)")
            }
        }
    }

    func testContentTakesItsWidthFromTheScrollViewNotThePanelsWidthConstant() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient/Views")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        let fixedWidth = try NSRegularExpression(pattern: #"\.frame\(\s*width:\s*[A-Z]\w*(\.\w+)*\.width\s*-"#)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.split(separator: "\n").map(String.init) {
                XCTAssertNil(fixedWidth.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                             "\(file.lastPathComponent) sizes content from a panel's width constant: \(line)")
            }
        }
    }

    func testSettingsAndDiffViewsTakeTokenValuesFromTheDesignSystem() throws {
        let views = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient/Views")
        let files = [
            "DiffCommentViews", "DiffPane", "DiffFileContent", "CodexFileChangeCard", "MarkdownReviewView",
            "GitDiscardReviewSheet", "CodexReviewTargetSheet", "HarnessSettings/HarnessSettingsSheet",
            "AppShell/CLIUpdateSettingsView", "AppShell/ConnectorSettingsView", "AppShell/ExternalAgentBridgeSettings",
            "AppShell/KeyboardShortcutsSettings", "AppShell/RemoteSettingsView", "AppShell/SettingsCenter",
            "AppShell/VaultSettingsView", "AppShell/YardletAccountSettingsView",
            "AppShell/YardletInstructionsSettingsView", "AccountListView", "AccountCenterView",
            "AccountRemovalSheet", "AccountHomeShareSheet", "ProviderConnectionsView",
        ]
        let space = "(4|8|12|16|20|24|32|48)"
        let literals = [
            #"\b(spacing|rowSpacing): \#(space)\b(?!\.)"#,
            #"\.padding\(((\.\w+|\[[^\]]*\]), )?([^()]*[?:+] )?\#(space)( :[^()]*)?\)"#,
            #"cornerRadius: (6|8|12)\b"#,
        ]
        for file in files {
            let text = try String(contentsOf: views.appending(path: "\(file).swift"), encoding: .utf8)
            for line in text.split(separator: "\n").map(String.init) {
                for literal in literals {
                    XCTAssertNil(line.range(of: literal, options: .regularExpression),
                                 "\(file).swift writes a ParitySpace or ParityRadius value as a number: \(line)")
                }
            }
        }
    }

    func testWindowsHandlersTakeTheirControlFromTheSenderNotAWeakWrapper() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient/WinUI")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        let handler = try NSRegularExpression(pattern: #"\.addHandler\s*\{\s*\[([^\]]*)\]"#)
        let weakCapture = try NSRegularExpression(pattern: #"\bweak\s+(?!self\b)\w+"#)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in handler.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                let captures = String(text[range])
                XCTAssertNil(weakCapture.firstMatch(in: captures, range: NSRange(captures.startIndex..., in: captures)),
                             "\(file.lastPathComponent) holds a control weakly in an event handler: [\(captures)]")
            }
        }
    }

    func testWindowsOpensThingsOnlyAwayFromTheWindowsThread() throws {
        let sources = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        let places = ["WindowsShellOpening.swift", "WindowsFileExplorer.swift"]
        for file in files where !places.contains(file.lastPathComponent) {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("ShellExecute"),
                           "\(file.lastPathComponent) opens something itself: Windows handles input meanwhile, which ends the app")
        }
    }

    func testTheMenuBarOffersEveryTitleBarAction() throws {
        let views = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient/Views/AppShell")
        let menus = try ["TaskCommands.swift", "SplitCommands.swift", "ConversationFindCommands.swift"]
            .map { try String(contentsOf: views.appending(path: $0), encoding: .utf8) }.joined()
        let keys = ["New task", "New Tab", "Back", "Forward", "Rename task", "Pin Tab", "Unpin Tab", "Close Tab",
                    "Reopen Closed Tab", "Archive task", "Find"]
        for key in keys {
            XCTAssertTrue(menus.contains("\"\(key)\""), key)
        }
        for title in ["TaskCommandTitle.sidebar(", "TaskCommandTitle.sidePanel(", "TaskCommandTitle.terminal(",
                      "TaskCommandTitle.activity(", "TaskCommandTitle.pin(", "sessionRail?.toggleTitle("] {
            XCTAssertTrue(menus.contains(title), title)
        }
    }
}
