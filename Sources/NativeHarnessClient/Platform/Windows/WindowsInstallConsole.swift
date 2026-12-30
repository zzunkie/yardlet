import Foundation

enum WindowsInstallConsole {
    static func open(_ option: CLIInstallOption) throws -> WindowsSignInConsole {
        guard let shell = CLIInstallCatalog.localTool(named: "powershell") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "powershell.exe"])
        }
        return try WindowsSignInConsole.open(AccountInteractiveCommand(
            executableURL: shell, arguments: CLIInstallRecipe.powerShellArguments(script(for: option)), initialInput: nil,
            operation: .install, interaction: .terminalRequired))
    }

    static func failure(of harness: HarnessKind, exitCode: UInt32?, isFound: Bool) -> String? {
        guard exitCode == 0, !isFound else { return nil }
        return L10n.format("The installer ended without an error, but %@ wasn't found. It may need another program first; see the guide.",
                           harness.displayName)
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

    static func keepingFailures(_ program: URL, arguments: [String],
                                lookup: ExecutableLookup = .current) -> (executable: URL, arguments: [String])? {
        CLIInstallCatalog.localTool(named: "powershell").map { shell in
            let command = ([lookup.nativePath(program)] + arguments).map(quoted).joined(separator: " ")
            return (shell, CLIInstallRecipe.powerShellArguments("& \(command); \(waitingAfterFailure())"))
        }
    }

    static func waitingAfterFailure(_ first: [String] = []) -> String {
        ([
            "$code = if ($null -eq $LASTEXITCODE) { 1 } else { $LASTEXITCODE }",
            "if ($code -eq 0) { exit 0 }"
        ] + first + [
            "Write-Host",
            "[void](Read-Host \(quoted(L10n.string("Press Enter to close this window"))))",
            "exit $code"
        ]).joined(separator: "; ")
    }

    static func quoted(_ words: String) -> String {
        PowerShellText.literal(words)
    }
}
