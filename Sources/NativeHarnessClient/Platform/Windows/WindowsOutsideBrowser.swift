import Foundation
import WinSDK

enum WindowsOutsideLink {
    static let flag = "--outside-link"
    static let pageKinds: Set<String> = ["htm", "html", "xht", "xhtml"]

    static func isStart(_ arguments: [String]) -> Bool { arguments.dropFirst().first == flag }

    static func link(in arguments: [String]) -> URL? {
        guard isStart(arguments), arguments.count == 3 else { return nil }
        let text = arguments[2]
        guard let link = PathRules.current.isAbsolute(text) ? URL(filePath: text) : URL(string: text) else { return nil }
        return accepts(link) ? link : nil
    }

    static func accepts(_ link: URL) -> Bool {
        switch link.scheme?.lowercased() {
        case "http", "https": link.host()?.isEmpty == false
        case "file": pageKinds.contains(link.pathExtension.lowercased())
        default: false
        }
    }
}

enum WindowsOutsideBrowser {
    static let longestShellAddress = 2_000
    private static let longestLine = 32_000

    static func open(_ url: URL) -> Bool {
        guard !url.isFileURL || !url.nativePath.utf8.contains(UInt8(ascii: "\"")) else {
            _ = MessageBeep(UINT(MB_ICONWARNING))
            return false
        }
        guard opensInYardlet(url) else {
            if let direct = registeredCommand(for: url).flatMap({ Self.direct($0, for: url) }),
               WindowsRelaunch.start(direct.program, line: direct.line) { return true }
            return start(url.isFileURL ? url.nativePath : url.absoluteString)
        }
        guard let browser = other(than: YardletProduct.name) else {
            _ = MessageBeep(UINT(MB_ICONWARNING))
            return false
        }
        if let direct = direct("\"\(browser)\" \"%1\"", for: url),
           WindowsRelaunch.start(direct.program, line: direct.line) { return true }
        return start(browser, parameters: parameters(for: url))
    }

    static func direct(_ command: String, for url: URL) -> (program: String, line: String)? {
        guard !url.isFileURL, url.absoluteString.utf16.count > longestShellAddress, command.contains("%1"),
              let program = WindowsRegistry.program(of: command) else { return nil }
        let address = url.absoluteString.replacingOccurrences(of: "\"", with: "%22")
        let line = command.replacingOccurrences(of: "%1", with: address)
        return line.utf16.count <= longestLine ? (program, line) : nil
    }

    static func parameters(for url: URL) -> String {
        "\"\(url.absoluteString.replacingOccurrences(of: "\"", with: "%22"))\""
    }

    static func isYardlet(_ command: String?) -> Bool {
        command?.contains(" \(WindowsOutsideLink.flag) ") == true
    }

    static func choice(of commands: [String], exists: (String) -> Bool) -> String? {
        let programs = commands.filter { !isYardlet($0) }.compactMap(WindowsRegistry.program(of:))
            .filter { !$0.lowercased().hasSuffix("\\iexplore.exe") && exists($0) }
        return programs.first { $0.lowercased().hasSuffix("\\msedge.exe") } ?? programs.first
    }

    private static func opensInYardlet(_ url: URL) -> Bool {
        isYardlet(registeredCommand(for: url))
    }

    private static func registeredCommand(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        return WindowsExternalApps.registered(ASSOCSTR_COMMAND, for: url.isFileURL ? ".\(url.pathExtension)" : scheme)
    }

    private static func other(than name: String) -> String? {
        let key = WindowsBrowserRegistration.clientsKey
        let commands = [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE].flatMap { root in
            WindowsRegistry.keys(of: key, in: root).filter { $0 != name }.compactMap {
                WindowsRegistry.text("\(key)\\\($0)\\shell\\open\\command", in: root)
            }
        }
        return choice(of: commands) { FileManager.default.fileExists(atPath: $0) }
    }

    private static func start(_ target: String, parameters: String = "") -> Bool {
        let result = "open".withCString(encodedAs: UTF16.self) { verb in
            target.withCString(encodedAs: UTF16.self) { target in
                parameters.withCString(encodedAs: UTF16.self) { parameters in
                    ShellExecuteW(nil, verb, target, parameters, nil, SW_SHOWNORMAL)
                }
            }
        }
        return Int(bitPattern: result) > 32
    }
}
