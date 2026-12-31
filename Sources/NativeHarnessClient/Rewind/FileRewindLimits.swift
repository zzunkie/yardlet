import Foundation

struct FileRewindLimits: Equatable, Sendable {
    var newFileByteLimit: Int64 = 2 * 1024 * 1024
    var fileByteLimit: Int64 = 16 * 1024 * 1024
    var fileCountLimit = 60_000
    var workspaceByteLimit: Int64 = 2 * 1024 * 1024 * 1024
    var captureBudget: Duration = .seconds(20)
    var gitTimeout: Duration = .seconds(15)
    var retention: TimeInterval = 7 * 24 * 60 * 60
    var storageCap: Int64 = 4 * 1024 * 1024 * 1024
    var evictionInterval: TimeInterval = 60 * 60
    var trustedStampAge: TimeInterval = 2

    static let standard = FileRewindLimits()
}
