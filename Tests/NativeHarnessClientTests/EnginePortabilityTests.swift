import Foundation
import XCTest

/// Keeps the shared engine free of new macOS-only code (docs/PLATFORM_PORTABILITY.md).
/// Every source file outside the screen and platform layers is engine code, so a new folder
/// is scanned by default. Existing violations are listed per file and may only shrink.
final class EnginePortabilityTests: XCTestCase {
    /// Screen and platform layers. Everything else under the app target is engine code.
    private static let nonEnginePaths = [
        "Views/", "WinUI/", "Browser/", "Development/", "Platform/", "NativeHarnessClientApp.swift"
    ]

    /// Existing engine violations, by file. Remove an entry when its file stops matching,
    /// and never add one: move the macOS code to `Platform/macOS/` behind a small protocol.
    private static let allowedViolations: [String: Set<String>] = [:]

    /// Lower this when an entry leaves the list; never raise it.
    private static let allowedViolationCeiling = 0

    private static let forbiddenModules = [
        "SwiftUI", "AppKit", "UIKit", "Cocoa", "WebKit", "SwiftTerm", "Darwin", "Security",
        "UserNotifications", "CryptoKit", "CoreServices", "Carbon", "ServiceManagement",
        "IOKit", "CoreGraphics", "QuartzCore", "Combine", "OSLog", "os",
        // Links the Linux host to libxml2, which several distributions do not install.
        "FoundationXML"
    ]

    private static let rules: [(name: String, pattern: String)] = [
        ("Darwin-qualified symbol", #"\bDarwin\.\w+"#),
        ("POSIX process control",
         #"(?<![\w.])(?:kill|killpg|waitpid|wait4|setpgid|getpgid|setsid|signal|sigaction|usleep)\s*\("#
            + #"|\bSIG(?:HUP|INT|QUIT|KILL|TERM|CHLD|PIPE|USR1|USR2|STOP|CONT|TSTP)\b|\bpid_t\b"#),
        ("Darwin process inspection",
         #"(?<![\w.])(?:proc_\w+|sysctl|sysctlbyname)\s*\(|\bkinfo_proc\b|\bKERN_PROC\w*"#),
        ("PTY", #"(?<![\w.])(?:forkpty|openpty|posix_openpt|grantpt|unlockpt|ptsname|login_tty)\s*\("#),
        ("posix_spawn", #"\bposix_spawn\w*"#),
        ("Darwin file cloning", #"(?<![\w.])(?:copyfile|clonefile|fclonefileat)\s*\(|\bCOPYFILE_\w+"#),
        ("Keychain", #"\b(?:SecItem\w+|SecKeychain\w*|SecAccess\w*|kSec\w+|errSec\w+|OSStatus)\b"#),
        ("UserNotifications type", #"\bUN[A-Z][a-z]\w*"#),
        ("AppKit type",
         #"\b(?:NSWorkspace|NSPasteboard|NSImage|NSColor|NSFont|NSApplication|NSApp|NSScreen|NSSound"#
            + #"|NSAlert|NSOpenPanel|NSSavePanel|NSRunningApplication|NSView|NSWindow|NSEvent|NSMenu"#
            + #"|NSCursor|NSHostingView|NSViewRepresentable|NSStatusBar|UIApplication|UIImage|UIColor)\b"#),
        ("File system events", #"\bFSEvent\w*|\bkqueue\b|\bmakeFileSystemObjectSource\b"#),
        // swift-corelibs-foundation does not provide these outside Apple platforms.
        ("Apple-only Foundation API",
         #"\b(?:NSDataDetector|NSAppleScript|NSUserAppleScriptTask|DistributedNotificationCenter"#
            + #"|NSXPCConnection|NSUserNotification)\b"#),
        ("macOS system URL", #"x-apple\.[\w.-]+"#)
    ]

    func testEngineFilesTakeOnNoNewUIFrameworksOrDarwinOnlyAPIs() throws {
        let sources = try Self.engineSources()
        XCTAssertTrue(sources.keys.contains("AppModel.swift"), "The engine scan found no sources")
        for (path, text) in sources.sorted(by: { $0.key < $1.key }) {
            let found = try Self.violations(in: text)
            let allowed = Self.allowedViolations[path] ?? []
            let added = found.subtracting(allowed)
            XCTAssertTrue(
                added.isEmpty,
                "\(path) uses \(added.sorted()). Keep engine code portable; put the macOS part in Platform/macOS/."
            )
        }
    }

    func testAllowedViolationsOnlyShrink() throws {
        let sources = try Self.engineSources()
        for (path, allowed) in Self.allowedViolations.sorted(by: { $0.key < $1.key }) {
            guard let text = sources[path] else {
                XCTFail("\(path) is no longer an engine source; remove it from the allowed violations")
                continue
            }
            let stale = allowed.subtracting(try Self.violations(in: text))
            XCTAssertTrue(stale.isEmpty, "\(path) no longer uses \(stale.sorted()); remove those entries")
        }
        let count = Self.allowedViolations.values.map(\.count).reduce(0, +)
        XCTAssertLessThanOrEqual(count, Self.allowedViolationCeiling, "The allowed violations grew")
    }

    func testScannerCatchesEachCategory() throws {
        let sample = """
        import SwiftUI
        @preconcurrency import SwiftTerm
        _ = Darwin.kill(pid, SIGKILL)
        _ = copyfile(a, b, nil, 0)
        let status: OSStatus = SecItemCopyMatching(query, nil)
        NSWorkspace.shared.open(url)
        let detector = try NSDataDetector(types: 0)
        // import AppKit in a comment is not a violation
        process.terminate()
        """
        XCTAssertEqual(try Self.violations(in: sample), [
            "import SwiftUI", "import SwiftTerm", "Darwin-qualified symbol", "POSIX process control",
            "Darwin file cloning", "Keychain", "AppKit type", "Apple-only Foundation API"
        ])
    }

    func testEngineFilesReferenceNoNonPortablePlatformOrScreenSymbols() throws {
        let targetSources = try Self.appTargetSources()
        let symbols = Self.nonPortableSymbols(in: targetSources)
        XCTAssertTrue(symbols.types.contains("MacShortcut"))
        XCTAssertTrue(symbols.types.contains("MacShortcutPreferences"))
        for (path, text) in targetSources.engine.sorted(by: { $0.key < $1.key }) {
            let found = Self.referencedSymbols(in: text, from: symbols)
            XCTAssertTrue(
                found.isEmpty,
                "\(path) references non-portable platform/screen symbols \(found.sorted()). Move the platform-specific part out of the engine and provide a Platform/Portable/ counterpart."
            )
        }
    }

    func testNonPortableSymbolScannerCatchesMacOSSymbolsAndIgnoresCommentsAndStrings() throws {
        let symbols = SymbolSet(
            types: ["MacShortcut", "MacShortcutPreferences", "MacKeyChord"],
            functions: ["isMacSystemHotKey"]
        )
        let sample = """
        #if os(macOS)
        let text = MacShortcutPreferences.shared.binding(for: .composerSend)?.displayText ?? ""
        let label = "\\(MacShortcut.composerSend.id)"
        _ = isMacSystemHotKey(event)
        #endif
        // MacKeyChord in a line comment
        /* MacKeyChord in a block comment */
        let literal = "MacKeyChord"
        let rawLiteral = #"MacKeyChord"#
        let member = value.MacKeyChord
        let variable = isMacSystemHotKey
        """
        XCTAssertEqual(
            Self.referencedSymbols(in: sample, from: symbols),
            ["MacShortcut", "MacShortcutPreferences", "isMacSystemHotKey"]
        )
    }

    private struct AppTargetSources {
        var engine: [String: String] = [:]
        var portable: [String: String] = [:]
        var nonPortable: [String: String] = [:]
    }

    private struct SymbolSet {
        var types: Set<String> = []
        var functions: Set<String> = []
    }

    private struct SwiftToken {
        let text: String
        let isIdentifier: Bool
        let isBackticked: Bool
        let precededByDot: Bool
        let followedByOpenParen: Bool
        let braceDepth: Int
    }

    private static let portablePath = "Platform/Portable/"

    private static func appTargetSources() throws -> AppTargetSources {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/NativeHarnessClient", directoryHint: .isDirectory)
            .standardizedFileURL
        let rootPath = root.path(percentEncoded: false)
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var result = AppTargetSources()
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let path = String(url.standardizedFileURL.path(percentEncoded: false).dropFirst(rootPath.count))
            let content = try String(contentsOf: url, encoding: .utf8)
            if path.hasPrefix(portablePath) {
                result.portable[path] = content
            } else if nonEnginePaths.contains(where: { path == $0 || path.hasPrefix($0) }) {
                result.nonPortable[path] = content
            } else {
                result.engine[path] = content
            }
        }
        XCTAssertTrue(result.engine.keys.contains("AppModel.swift"))
        XCTAssertTrue(result.portable.keys.contains("Platform/Portable/PortableServices.swift"))
        XCTAssertTrue(result.nonPortable.keys.contains("Platform/macOS/MacShortcutPreferences.swift"))
        return result
    }

    private static func nonPortableSymbols(in sources: AppTargetSources) -> SymbolSet {
        var nonPortable = SymbolSet()
        for text in sources.nonPortable.values {
            let declared = declaredSymbols(in: text, topLevelOnly: true)
            nonPortable.types.formUnion(declared.types)
            nonPortable.functions.formUnion(declared.functions)
        }
        var portable = SymbolSet()
        for text in sources.portable.values {
            let declared = declaredSymbols(in: text, topLevelOnly: true)
            portable.types.formUnion(declared.types)
            portable.functions.formUnion(declared.functions)
        }
        var engine = SymbolSet()
        for text in sources.engine.values {
            let declared = declaredSymbols(in: text, topLevelOnly: false)
            engine.types.formUnion(declared.types)
            engine.functions.formUnion(declared.functions)
        }
        return SymbolSet(
            types: nonPortable.types.subtracting(portable.types).subtracting(engine.types),
            functions: nonPortable.functions.subtracting(portable.functions).subtracting(engine.functions)
        )
    }

    private static func referencedSymbols(in source: String, from symbols: SymbolSet) -> Set<String> {
        var found = Set<String>()
        for token in scanSwiftTokens(source) where token.isIdentifier && !token.precededByDot {
            if symbols.types.contains(token.text) {
                found.insert(token.text)
            } else if token.followedByOpenParen, symbols.functions.contains(token.text) {
                found.insert(token.text)
            }
        }
        return found
    }

    private static let typeDeclarationKeywords: Set<String> = [
        "struct", "class", "enum", "protocol", "actor", "typealias"
    ]
    private static let classMemberModifiers: Set<String> = [
        "var", "let", "func", "subscript", "override", "final", "private", "fileprivate",
        "internal", "public", "package", "open", "nonisolated", "static"
    ]
    private static let declarationModifiers: Set<String> = [
        "public", "package", "internal", "private", "fileprivate", "open", "final", "indirect",
        "nonisolated", "lazy", "weak", "unowned", "mutating", "nonmutating", "consuming",
        "borrowing", "async", "distributed", "dynamic", "optional", "required", "convenience",
        "prefix", "postfix", "infix"
    ]

    private static func declaredSymbols(in source: String, topLevelOnly: Bool) -> SymbolSet {
        let tokens = scanSwiftTokens(source)
        var result = SymbolSet()
        for index in tokens.indices {
            let token = tokens[index]
            guard token.isIdentifier, !token.isBackticked, !token.precededByDot else { continue }
            if topLevelOnly, token.braceDepth != 0 { continue }
            let isType = typeDeclarationKeywords.contains(token.text)
            let isFunc = token.text == "func"
            guard isType || isFunc else { continue }
            let nextIndex = index + 1
            guard nextIndex < tokens.count, tokens[nextIndex].isIdentifier else { continue }
            let name = tokens[nextIndex]
            if token.text == "class", !name.isBackticked, classMemberModifiers.contains(name.text) { continue }
            if topLevelOnly, hasPrivateModifier(before: index, in: tokens) { continue }
            if isType {
                result.types.insert(name.text)
            } else {
                result.functions.insert(name.text)
            }
        }
        return result
    }

    private static func hasPrivateModifier(before index: Int, in tokens: [SwiftToken]) -> Bool {
        var cursor = index - 1
        while cursor >= 0 {
            let token = tokens[cursor]
            if token.text == ")" {
                var depth = 1
                cursor -= 1
                while cursor >= 0, depth > 0 {
                    if tokens[cursor].text == ")" { depth += 1 }
                    else if tokens[cursor].text == "(" { depth -= 1 }
                    cursor -= 1
                }
                continue
            }
            if token.isIdentifier, !token.isBackticked {
                if token.text == "private" || token.text == "fileprivate" { return true }
                if declarationModifiers.contains(token.text) {
                    cursor -= 1
                    continue
                }
                if cursor > 0, tokens[cursor - 1].text == "@" {
                    cursor -= 2
                    continue
                }
            }
            break
        }
        return false
    }

    private static func scanSwiftTokens(_ source: String) -> [SwiftToken] {
        struct StringState {
            let hashes: Int
            let multiline: Bool
            var parenDepth: Int
        }

        let bytes = Array(source.utf8)
        let count = bytes.count
        var index = 0
        var braceDepth = 0
        var lastSignificantByte: UInt8 = 0
        var interpolations: [StringState] = []
        var tokens: [SwiftToken] = []

        func isIdentStart(_ byte: UInt8) -> Bool {
            (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
        }
        func isIdentContinue(_ byte: UInt8) -> Bool {
            isIdentStart(byte) || (byte >= 48 && byte <= 57)
        }
        func isWhitespace(_ byte: UInt8) -> Bool {
            byte == 32 || byte == 9 || byte == 10 || byte == 13
        }
        func matchesQuotes(_ start: Int, count quoteCount: Int, hashes: Int) -> Bool {
            guard start + quoteCount + hashes <= count else { return false }
            for offset in 0..<quoteCount where bytes[start + offset] != 34 { return false }
            for offset in 0..<hashes where bytes[start + quoteCount + offset] != 35 { return false }
            return true
        }
        func matchesEscape(_ start: Int, hashes: Int) -> Bool {
            guard start + 1 + hashes <= count, bytes[start] == 92 else { return false }
            for offset in 0..<hashes where bytes[start + 1 + offset] != 35 { return false }
            return true
        }
        func consumeStringBody(hashes: Int, multiline: Bool) {
            let quoteCount = multiline ? 3 : 1
            while index < count {
                if !multiline, bytes[index] == 10 {
                    index += 1
                    return
                }
                if matchesQuotes(index, count: quoteCount, hashes: hashes) {
                    index += quoteCount + hashes
                    return
                }
                if matchesEscape(index, hashes: hashes) {
                    let afterEscape = index + 1 + hashes
                    if afterEscape < count, bytes[afterEscape] == 40 {
                        index = afterEscape + 1
                        interpolations.append(StringState(hashes: hashes, multiline: multiline, parenDepth: 1))
                        lastSignificantByte = 40
                        return
                    }
                    index = min(afterEscape + 1, count)
                    continue
                }
                index += 1
            }
        }
        func nextNonWhitespaceByte(from start: Int) -> UInt8? {
            var cursor = start
            while cursor < count, isWhitespace(bytes[cursor]) { cursor += 1 }
            return cursor < count ? bytes[cursor] : nil
        }

        while index < count {
            let byte = bytes[index]
            if isWhitespace(byte) {
                index += 1
                continue
            }
            if byte == 47, index + 1 < count, bytes[index + 1] == 47 {
                index += 2
                while index < count, bytes[index] != 10 { index += 1 }
                continue
            }
            if byte == 47, index + 1 < count, bytes[index + 1] == 42 {
                var depth = 1
                index += 2
                while index < count, depth > 0 {
                    if bytes[index] == 47, index + 1 < count, bytes[index + 1] == 42 {
                        depth += 1
                        index += 2
                    } else if bytes[index] == 42, index + 1 < count, bytes[index + 1] == 47 {
                        depth -= 1
                        index += 2
                    } else {
                        index += 1
                    }
                }
                continue
            }
            if byte == 34 || byte == 35 {
                var hashes = 0
                var cursor = index
                while cursor < count, bytes[cursor] == 35 {
                    hashes += 1
                    cursor += 1
                }
                if cursor < count, bytes[cursor] == 34 {
                    let multiline = cursor + 2 < count && bytes[cursor + 1] == 34 && bytes[cursor + 2] == 34
                    index = cursor + (multiline ? 3 : 1)
                    lastSignificantByte = 34
                    consumeStringBody(hashes: hashes, multiline: multiline)
                    continue
                }
            }
            if byte == 96 {
                let start = index + 1
                var cursor = start
                while cursor < count, bytes[cursor] != 96, bytes[cursor] != 10 { cursor += 1 }
                if cursor < count, bytes[cursor] == 96, cursor > start {
                    let text = String(decoding: bytes[start..<cursor], as: UTF8.self)
                    let next = nextNonWhitespaceByte(from: cursor + 1)
                    tokens.append(SwiftToken(
                        text: text,
                        isIdentifier: true,
                        isBackticked: true,
                        precededByDot: lastSignificantByte == 46,
                        followedByOpenParen: next == 40,
                        braceDepth: braceDepth
                    ))
                    index = cursor + 1
                    lastSignificantByte = 96
                    continue
                }
            }
            if isIdentStart(byte) {
                let start = index
                index += 1
                while index < count, isIdentContinue(bytes[index]) { index += 1 }
                let text = String(decoding: bytes[start..<index], as: UTF8.self)
                let next = nextNonWhitespaceByte(from: index)
                tokens.append(SwiftToken(
                    text: text,
                    isIdentifier: true,
                    isBackticked: false,
                    precededByDot: lastSignificantByte == 46,
                    followedByOpenParen: next == 40,
                    braceDepth: braceDepth
                ))
                lastSignificantByte = bytes[index - 1]
                continue
            }
            if byte == 123 {
                braceDepth += 1
            } else if byte == 125 {
                braceDepth = max(0, braceDepth - 1)
            } else if byte == 40, !interpolations.isEmpty {
                interpolations[interpolations.count - 1].parenDepth += 1
            } else if byte == 41, !interpolations.isEmpty {
                interpolations[interpolations.count - 1].parenDepth -= 1
                if interpolations[interpolations.count - 1].parenDepth == 0 {
                    let state = interpolations.removeLast()
                    index += 1
                    lastSignificantByte = 41
                    consumeStringBody(hashes: state.hashes, multiline: state.multiline)
                    continue
                }
            }
            if byte == 40 || byte == 41 || byte == 64 || byte == 59 {
                tokens.append(SwiftToken(
                    text: String(UnicodeScalar(byte)),
                    isIdentifier: false,
                    isBackticked: false,
                    precededByDot: false,
                    followedByOpenParen: false,
                    braceDepth: braceDepth
                ))
            }
            lastSignificantByte = byte
            index += 1
        }
        return tokens
    }

    /// The app target, and the library the app shares with the Yardlet MCP server (`yardlet-mcp`),
    /// whose sources are keyed with its target name.
    private static let engineTargets = ["NativeHarnessClient", "YardletAgentTools"]

    private static func engineSources() throws -> [String: String] {
        let sourcesRoot = URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources", directoryHint: .isDirectory)
        var sources: [String: String] = [:]
        for target in engineTargets {
            let root = sourcesRoot.appending(path: target, directoryHint: .isDirectory).standardizedFileURL
            let rootPath = root.path(percentEncoded: false)
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                let path = String(url.standardizedFileURL.path(percentEncoded: false).dropFirst(rootPath.count))
                guard !nonEnginePaths.contains(where: { path == $0 || path.hasPrefix($0) }) else { continue }
                let key = target == engineTargets[0] ? path : "\(target)/\(path)"
                sources[key] = try String(contentsOf: url, encoding: .utf8)
            }
        }
        XCTAssertTrue(sources.keys.contains("YardletAgentTools/MCPServer.swift"), "The shared tool library was not scanned")
        return sources
    }

    private static func violations(in source: String) throws -> Set<String> {
        let code = source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        let range = NSRange(code.startIndex..., in: code)
        var found = Set<String>()

        let modules = forbiddenModules.joined(separator: "|")
        let imports = try NSRegularExpression(
            pattern: #"^\s*(?:@\w+\s+)*import\s+(?:(?:struct|class|enum|protocol|func|var|let|typealias)\s+)?("#
                + modules + #")\b"#,
            options: .anchorsMatchLines
        )
        for match in imports.matches(in: code, range: range) {
            if let module = Range(match.range(at: 1), in: code) { found.insert("import \(code[module])") }
        }
        for rule in rules where try NSRegularExpression(pattern: rule.pattern).firstMatch(in: code, range: range) != nil {
            found.insert(rule.name)
        }
        return found
    }
}
