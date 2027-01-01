#if os(Windows)
import Foundation

extension CLIFailureWords {
    static func fileWords(_ code: String, _ path: String?) -> String? {
        let name = path.map { URL(filePath: $0).lastPathComponent }
        return switch code {
        case "ENOSPC": WindowsErrorWords.full
        case "EBUSY": name.map { L10n.format("Another program has “%@” open. Close it there, then try again.", $0) }
        case "EPERM", "EACCES": WindowsErrorWords.refused(name)
        default: nil
        }
    }
}
#endif
