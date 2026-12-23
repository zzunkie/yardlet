import Foundation

enum WindowsInstallConsole {
    static func open(_ option: CLIInstallOption) throws -> WindowsSignInConsole {
        guard let shell = CLIInstallCatalog.localTool(named: "powershell") else { throw CocoaError(.fileNoSuchFile) }
        return try WindowsSignInConsole.open(AccountInteractiveCommand(
            executableURL: shell, arguments: CLIInstallRecipe.powerShellArguments(script(for: option)), initialInput: nil,
            operation: .install, interaction: .terminalRequired))
    }

    static func script(for option: CLIInstallOption, lookup: ExecutableLookup = .current) -> String {
        let command = ([lookup.nativePath(option.executableURL)] + option.arguments).map(quoted).joined(separator: " ")
        return [
            "Write-Host \(quoted("> " + option.commandText))",
            "Write-Host",
            "& \(command)",
            "if ($LASTEXITCODE -eq 0) { Start-Sleep 2; exit 0 }",
            "$code = $LASTEXITCODE",
            "Write-Host",
            "[void](Read-Host \(quoted(L10n.string("Press Enter to close this window"))))",
            "exit $code"
        ].joined(separator: "; ")
    }

    private static func quoted(_ words: String) -> String {
        "'" + words.replacingOccurrences(of: "'", with: "''") + "'"
    }
}
