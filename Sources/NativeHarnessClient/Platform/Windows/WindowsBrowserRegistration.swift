import Foundation
import WinSDK

enum WindowsBrowserRegistration {
    struct Value: Equatable {
        let key: String
        var name = ""
        let text: String
    }

    static let clientsKey = "Software\\Clients\\StartMenuInternet"
    static let clientKey = clientsKey + "\\\(YardletProduct.name)"
    static let listKey = "Software\\RegisteredApplications"
    static let pageKey = "Software\\Classes\\YardletHTML"
    static let linkKey = "Software\\Classes\\YardletURL"

    static func values(executable: String) -> [Value] {
        let program = "\"\(executable)\"", icon = executable + ",0"
        let command = "\(program) \(WindowsOutsideLink.flag) \"%1\""
        let abilities = clientKey + "\\Capabilities"
        let kinds = [(pageKey, L10n.string("HTML document")), (linkKey, "URL:\(YardletProduct.name)")]
        let classes = kinds.flatMap { key, title in
            [Value(key: key, text: title), Value(key: key + "\\DefaultIcon", text: icon),
             Value(key: key + "\\shell\\open\\command", text: command)]
        }
        let files = WindowsOutsideLink.pageKinds.sorted().map {
            Value(key: abilities + "\\FileAssociations", name: ".\($0)", text: "YardletHTML")
        }
        let links = ["http", "https"].map { Value(key: abilities + "\\URLAssociations", name: $0, text: "YardletURL") }
        return classes + [
            Value(key: linkKey, name: "URL Protocol", text: ""),
            Value(key: clientKey, text: YardletProduct.name),
            Value(key: clientKey + "\\DefaultIcon", text: icon),
            Value(key: clientKey + "\\shell\\open\\command", text: program),
            Value(key: abilities, name: "ApplicationName", text: YardletProduct.name),
            Value(key: abilities, name: "ApplicationDescription", text: L10n.string("Opens web pages in Yardlet's browser.")),
            Value(key: abilities, name: "ApplicationIcon", text: icon),
            Value(key: abilities + "\\StartMenu", name: "StartMenuInternet", text: YardletProduct.name)
        ] + files + links + [Value(key: listKey, name: YardletProduct.name, text: abilities)]
    }

    static func isInstalled(_ executable: URL) -> Bool {
        let portable = executable.deletingLastPathComponent().deletingLastPathComponent().appending(path: ".portable")
        return WindowsUpdater.feed(besides: executable) != nil && WindowsStartupEntry.command(for: executable) != nil
            && !FileManager.default.fileExists(atPath: portable.nativePath)
    }

    static func register(executable: URL?) -> String {
        guard !QABackground.isOn, !isDebugBuild, let executable, isInstalled(executable) else {
            return "default browser: not offered by this copy"
        }
        let missing = values(executable: executable.nativePath).filter {
            WindowsRegistry.text($0.key, name: $0.name) != $0.text
        }
        guard !missing.isEmpty else { return "default browser: offered" }
        let isOffered = missing.allSatisfy { WindowsRegistry.set($0.text, of: $0.key, name: $0.name) }
        tellWindows()
        return isOffered ? "default browser: offered now" : "default browser: not offered"
    }

    static func remove(executableFolder: URL?) -> String {
        guard let command = WindowsRegistry.text(clientKey + "\\shell\\open\\command") else { return "default browser: none" }
        guard WindowsRegistry.runs(command, from: executableFolder) else { return "default browser: left another registration" }
        let results = [WindowsRegistry.remove(name: YardletProduct.name, of: listKey)]
            + [pageKey, linkKey, clientKey].map { WindowsRegistry.remove($0) }
        tellWindows()
        return results.allSatisfy { $0 == 0 } ? "default browser: removed" : "default browser: not removed (\(results))"
    }

    private static func tellWindows() {
        SHChangeNotify(LONG(SHCNE_ASSOCCHANGED), UINT(SHCNF_IDLIST), nil, nil)
    }

    private static var isDebugBuild: Bool {
#if DEBUG
        true
#else
        false
#endif
    }
}
