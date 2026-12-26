import Foundation
import WinSDK
import YardletRemote

struct WindowsRemoteClientKeys: RemoteClientKeyStoring {
    let prefix: String

    static func live() -> Self {
        WindowsRemoteClientKeys(prefix: "\(YardletProduct.bundleIdentifier).remote/")
    }

    func load(hostID: String) -> RemoteKeyPair? {
        guard let blob = WindowsCredential.read(target(hostID)), let text = String(data: blob, encoding: .utf8),
              let key = RemoteEncoding.data(base64url: text) else { return nil }
        return try? RemoteKeyPair(privateKey: key)
    }

    func save(_ key: RemoteKeyPair, hostID: String) {
        WindowsCredential.write(Data(RemoteEncoding.base64url(key.privateKey).utf8), to: target(hostID))
    }

    func delete(hostID: String) {
        WindowsCredential.delete(target(hostID))
    }

    private func target(_ hostID: String) -> String { "\(prefix)client-\(hostID)" }
}

enum WindowsCredential {
    static func read(_ target: String) -> Data? { try? readOrThrow(target) }

    static func readOrThrow(_ target: String) throws -> Data? {
        try target.withCString(encodedAs: UTF16.self) { target in
            var credential: PCREDENTIALW?
            guard CredReadW(target, DWORD(CRED_TYPE_GENERIC), 0, &credential), let credential else {
                guard GetLastError() == DWORD(ERROR_NOT_FOUND) else { throw CocoaError(.fileReadUnknown) }
                return nil
            }
            defer { CredFree(credential) }
            guard let blob = credential.pointee.CredentialBlob, credential.pointee.CredentialBlobSize > 0 else { return nil }
            return Data(bytes: blob, count: Int(credential.pointee.CredentialBlobSize))
        }
    }

    @discardableResult
    static func write(_ data: Data, to target: String) -> Bool {
        var secret = Array(data)
        return target.withCString(encodedAs: UTF16.self) { target in
            "Yardlet".withCString(encodedAs: UTF16.self) { user in
                secret.withUnsafeMutableBufferPointer { blob in
                    var credential = CREDENTIALW()
                    credential.`Type` = DWORD(CRED_TYPE_GENERIC)
                    credential.TargetName = UnsafeMutablePointer(mutating: target)
                    credential.UserName = UnsafeMutablePointer(mutating: user)
                    credential.CredentialBlob = blob.baseAddress
                    credential.CredentialBlobSize = DWORD(blob.count)
                    credential.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)
                    return CredWriteW(&credential, 0)
                }
            }
        }
    }

    static func delete(_ target: String) {
        _ = target.withCString(encodedAs: UTF16.self) { CredDeleteW($0, DWORD(CRED_TYPE_GENERIC), 0) }
    }
}

extension RemoteHostDirectory {
    static func live() -> RemoteHostDirectory {
        let root = (try? AppModel.windowsStorageRootURL()) ?? FileManager.default.temporaryDirectory
        let file = root.appending(path: "remote", directoryHint: .isDirectory).appending(path: "hosts.json")
        let caches = root.appending(path: "Cache", directoryHint: .isDirectory).appending(path: "remote", directoryHint: .isDirectory)
        let hello = RemoteHandshakeHello(
            name: ProcessInfo.processInfo.environment["COMPUTERNAME"] ?? "Windows", platform: "windows",
            appVersion: PrivateFeedbackContext.installedVersion ?? "dev")
        let directory = RemoteHostDirectory(store: .file(file), keys: WindowsRemoteClientKeys.live(), hello: hello,
                                            cacheRoot: caches, discovery: .dnsService)
        directory.copyText = { _ = ConversationStyle.copy($0) }
        return directory
    }
}
