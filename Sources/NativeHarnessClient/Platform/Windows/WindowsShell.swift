import Foundation

extension ShellLaunchEnvironment {
    static func userLoginShell(environment: [String: String] = ProcessInfo.processInfo.environment) -> ShellLaunchEnvironment {
        let lookup = ExecutableLookup.current
        let program = lookup.find("pwsh", inSearchPath: lookup.searchPath(in: environment))
            ?? CLIInstallCatalog.windowsTool(named: "pwsh", environment: environment, lookup: lookup)
            ?? CLIInstallCatalog.windowsTool(named: "powershell", environment: environment, lookup: lookup)
        return ShellLaunchEnvironment(executable: program.map(lookup.nativePath) ?? "powershell.exe", arguments: ["-NoLogo"])
    }

    func windowsEnvironment(base: [String: String] = RuntimeProcessEnvironment.app) -> [String: String] {
        let lookup = ExecutableLookup.current
        var values = lookup.normalized(base)
        for (name, value) in Self.terminalVariables where name != "PAGER" { lookup.set(name, to: value, in: &values) }
        for (name, value) in overrides { lookup.set(name, to: value, in: &values) }
        return values
    }
}
