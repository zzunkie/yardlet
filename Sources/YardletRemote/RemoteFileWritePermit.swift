import Foundation

public final class RemoteFileWritePermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true
    public init() {}
    public var isValid: Bool { lock.withLock { valid } }
    public func revoke() { lock.withLock { valid = false } }
}
