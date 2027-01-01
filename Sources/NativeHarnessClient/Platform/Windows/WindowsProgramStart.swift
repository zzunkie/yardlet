import Foundation
import WinSDK

enum WindowsProgramStart {
    private static let refusals = [ERROR_ACCESS_DENIED, ERROR_VIRUS_INFECTED, ERROR_VIRUS_DELETED, ERROR_ACCESS_DISABLED_BY_POLICY,
                                   ERROR_ACCESS_DISABLED_NO_SAFER_UI_BY_POLICY, ERROR_SYSTEM_INTEGRITY_POLICY_VIOLATION,
                                   ERROR_BAD_EXE_FORMAT, ERROR_EXE_MACHINE_TYPE_MISMATCH]
    private static let longCommand = 32_000
    private static let longestFolder = 258

    static func failure(_ error: any Error, of program: URL?, running executable: URL?, arguments: [String],
                        in folder: URL? = nil) -> any Error {
        let failure = error as NSError
        if failure.domain == NSCocoaErrorDomain, let folder, folder.nativePath.utf16.count > longestFolder {
            return CocoaError(.fileReadInvalidFileName, userInfo: [NSLocalizedDescriptionKey: L10n.format(
                "The path of “%@” is too long for Windows. Move it to a folder with a shorter path.", folder.lastPathComponent)])
        }
        guard failure.domain == NSCocoaErrorDomain, let program, let executable,
              let code = WindowsSystemErrorWords.code(failure).map({ Int32(bitPattern: $0) }) else { return error }
        var details = failure.userInfo
        if refusals.contains(code) {
            details[NSFilePathErrorKey] = executable.nativePath
        } else if [ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION].contains(code) {
            details[NSLocalizedDescriptionKey] = L10n.format(
                "“%@” is in use, perhaps by its own update. Try again in a moment.", executable.lastPathComponent)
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
