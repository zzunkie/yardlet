import Foundation
import WinSDK

enum WindowsProgramStart {
    private static let refusals = [ERROR_ACCESS_DENIED, ERROR_VIRUS_INFECTED, ERROR_VIRUS_DELETED, ERROR_ACCESS_DISABLED_BY_POLICY,
                                   ERROR_ACCESS_DISABLED_NO_SAFER_UI_BY_POLICY, ERROR_SYSTEM_INTEGRITY_POLICY_VIOLATION]
    private static let longCommand = 32_000

    static func failure(_ error: any Error, of program: URL?, running executable: URL?, arguments: [String]) -> any Error {
        let failure = error as NSError
        guard failure.domain == NSCocoaErrorDomain, let program, let executable,
              let code = WindowsSystemErrorWords.code(failure).map({ Int32(bitPattern: $0) }) else { return error }
        var details = failure.userInfo
        if refusals.contains(code) {
            details[NSFilePathErrorKey] = executable.nativePath
        } else if code == ERROR_FILENAME_EXCED_RANGE, WindowsCommandLine.joined(arguments).utf16.count > longCommand {
            details[NSLocalizedDescriptionKey] = L10n.format(
                "Windows can't hand this much text to “%@” when it starts. Shorten the message, or put the long part in a file and name that file.",
                program.lastPathComponent)
        } else {
            return error
        }
        return CocoaError(CocoaError.Code(rawValue: failure.code), userInfo: details)
    }
}
