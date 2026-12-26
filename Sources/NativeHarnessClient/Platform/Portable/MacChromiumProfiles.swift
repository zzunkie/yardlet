#if os(macOS)
import Foundation

extension BrowserLoginImport {
    static func chromiumProfiles(_ browser: Browser, root: URL, list: Data) -> [Profile] { [] }
    static func chromiumHostsQuery(_ handle: OpaquePointer, now: Date) -> String? { nil }
    static func chromiumVisitsQuery(_ handle: OpaquePointer, after: Int64) -> (sql: String, epoch: Int64)? { nil }
}
#endif
