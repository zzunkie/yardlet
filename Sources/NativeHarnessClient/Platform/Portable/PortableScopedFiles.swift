import Foundation

struct ScopedFiles {
    let root: URL
    func isDirectory(_ path: [String]) -> Bool { false }
    func isRegularFile(_ path: [String]) -> Bool { false }
    func isAbsent(_ path: [String]) -> Bool { true }
    func directories(_ path: [String], limit: Int) throws -> [String] { [] }
    func names(_ path: [String], limit: Int) throws -> [String] { [] }
    func openRegularFile(_ path: [String]) -> OpenFile? { nil }
    func createPrivateFile(_ path: [String]) -> Bool { false }
}
