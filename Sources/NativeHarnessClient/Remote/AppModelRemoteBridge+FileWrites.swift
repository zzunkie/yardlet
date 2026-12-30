import Foundation
import YardletRemote

extension AppModelRemoteBridge {
    func writeFile(taskID: String, path: String, data: Data, sha256: String,
                   permit: RemoteFileWritePermit) async -> RemoteError? {
        guard let session = session(taskID) else { return RemoteError(.notFound) }
        let scope = RemoteFileScope(folder: session.workspaceURL)
        return await RemoteFileReader.perform(in: scope) {
            Self.writeWorkspaceFile(path, data: data, sha256: sha256, in: scope, permit: permit)
        }
    }

    nonisolated static func writeWorkspaceFile(_ path: String, data: Data, sha256: String, in scope: RemoteFileScope,
                                               permit: RemoteFileWritePermit,
                                               home: String = NSHomeDirectory()) -> RemoteError? {
        guard data.count <= RemoteProtocol.maxWriteFileBytes else { return RemoteError(.tooLarge) }
        let target: RemoteFileWriteTarget
        switch RemoteFileReader.writeTarget(path, in: scope, home: home) {
        case let .success(found): target = found
        case let .failure(error): return error
        }
        do {
            try WorkspaceFileReplacement.replace(path: target.path, in: target.folder, with: data, expectedDigest: sha256,
                                                 maximumBytes: RemoteProtocol.maxWriteFileBytes) {
                guard permit.isValid else { throw RemoteError(.notAllowed, "Write files is off", reason: .fileWrites) }
            }
            return nil
        } catch let error as RemoteError {
            return error
        } catch WorkspaceFileError.changedOnDisk {
            return RemoteError(.notAllowed, "The file changed since it was read", reason: .fileChanged)
        } catch WorkspaceFileError.notAFile {
            return RemoteError(.notAllowed, "Not a file of the task's folder that can be written")
        } catch let error as CocoaError {
            return RemoteError(.unavailable, String(error.localizedDescription.prefix(500)), reason: .failed)
        } catch {
            return RemoteError(.unavailable, "The file could not be written")
        }
    }
}
