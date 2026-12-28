import Foundation

extension ShellLaunchEnvironment {
    static func userLoginShell(environment: [String: String] = RuntimeProcessEnvironment.app) -> ShellLaunchEnvironment {
        let lookup = ExecutableLookup.current
        let program = lookup.find("pwsh", inSearchPath: lookup.searchPath(in: environment))
            ?? CLIInstallCatalog.windowsTool(named: "pwsh", environment: environment, lookup: lookup)
            ?? CLIInstallCatalog.windowsTool(named: "powershell", environment: environment, lookup: lookup)
        return ShellLaunchEnvironment(executable: program.map(lookup.nativePath) ?? "powershell.exe", arguments: ["-NoLogo"])
    }

    func windowsEnvironment(base: [String: String] = RuntimeProcessEnvironment.app) -> [String: String] {
        let lookup = ExecutableLookup.current
        var values = isWhole ? [:] : lookup.normalized(base)
        for (name, value) in Self.terminalVariables where name != "PAGER" { lookup.set(name, to: value, in: &values) }
        for (name, value) in overrides { lookup.set(name, to: value, in: &values) }
        return values
    }
}

enum PowerShellText {
    static func literal(_ text: String) -> String {
        "'" + text.unicodeScalars.map { quotes.contains($0) ? "\($0)\($0)" : String($0) }.joined() + "'"
    }

    static func typed(_ text: String) -> String {
        let quoted = literal(text)
        guard quoted.unicodeScalars.contains(where: isKey) else { return quoted }
        return "(" + quoted.unicodeScalars.map { isKey($0) ? "'+[char]\($0.value)+'" : String($0) }.joined() + ")"
    }

    static func isKey(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control && scalar != "\n" && scalar != "\r"
    }

    private static let quotes: [Unicode.Scalar] = ["'", "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}"]
}
