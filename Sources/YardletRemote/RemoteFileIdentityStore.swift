import Foundation
#if canImport(Glibc)
import Glibc
#endif

public struct RemoteFileIdentityStore: RemoteIdentityStoring {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> RemoteIdentity? {
        let path = fileURL.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        #if canImport(Glibc)
        var status = stat()
        if stat(path, &status) == 0, status.st_mode & 0o077 != 0 { _ = chmod(path, 0o600) }
        #endif
        return try RemoteIdentity(stored: Data(contentsOf: fileURL))
    }

    public func save(_ identity: RemoteIdentity) throws {
        try RemotePrivateFile.write(identity.stored, to: fileURL)
    }
}
