import Foundation
#if canImport(os)
import os
#endif

enum RemoteLog {
#if canImport(os)
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.zzunkie.yardlet", category: "remote")
#endif

    static func notice(_ message: @autoclosure () -> String) {
#if canImport(os)
        let text = message()
        logger.notice("\(text, privacy: .public)")
#endif
    }

    static func device(_ id: String?) -> String {
        id.map { String($0.prefix(8)) } ?? "unpaired"
    }

    static func seconds(_ interval: TimeInterval) -> String {
        String(format: "%.1f s", interval)
    }

    static func error(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }
}
