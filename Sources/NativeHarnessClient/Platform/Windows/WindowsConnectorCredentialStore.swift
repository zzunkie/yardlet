import Foundation
import WinSDK

struct WindowsConnectorCredentialStore: ConnectorCredentialStoring {
    let directory: URL

    @MainActor
    static func live() -> Self {
        let root = (try? AppModel.windowsStorageRootURL()) ?? FileManager.default.temporaryDirectory
        return WindowsConnectorCredentialStore(
            directory: root.appending(path: "connector-credentials", directoryHint: .isDirectory))
    }

    private func file(_ id: Foundation.UUID) -> URL { directory.appending(path: id.uuidString) }

    func load(_ id: Foundation.UUID) throws -> ConnectorCredential? {
        guard let sealed = try StateFile.data(file(id)) else { return nil }
        return try JSONDecoder().decode(ConnectorCredential.self, from: WindowsDataProtection.unprotect(sealed))
    }

    func save(_ credential: ConnectorCredential, for id: Foundation.UUID) throws {
        let sealed = try WindowsDataProtection.protect(JSONEncoder().encode(credential))
        StateFile.settle(file(id))
        try StateFile.write(sealed, to: file(id))
    }

    func delete(_ id: Foundation.UUID) throws {
        StateFile.settle(file(id))
        try StateFile.remove(file(id))
    }
}

enum WindowsDataProtection {
    struct Refused: Error, LocalizedError {
        var call: String
        var code: DWORD

        var errorDescription: String? {
            L10n.format("Windows refused the connector's credential: %@", "\(call) error \(code)")
        }
    }

    private static let entropy = Array("\(YardletProduct.bundleIdentifier).connectors".utf8)

    static func protect(_ data: Data) throws -> Data {
        try transform(data, call: "CryptProtectData") { input, entropy, output in
            CryptProtectData(input, nil, entropy, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), output)
        }
    }

    static func unprotect(_ data: Data) throws -> Data {
        try transform(data, call: "CryptUnprotectData") { input, entropy, output in
            CryptUnprotectData(input, nil, entropy, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), output)
        }
    }

    private static func transform(
        _ data: Data, call: String,
        _ body: (UnsafeMutablePointer<DATA_BLOB>, UnsafeMutablePointer<DATA_BLOB>, UnsafeMutablePointer<DATA_BLOB>) -> Bool
    ) throws -> Data {
        var bytes = Array(data)
        var salt = entropy
        var output = DATA_BLOB()
        let succeeded = bytes.withUnsafeMutableBufferPointer { bytes in
            salt.withUnsafeMutableBufferPointer { salt in
                var input = DATA_BLOB(cbData: DWORD(bytes.count), pbData: bytes.baseAddress)
                var entropy = DATA_BLOB(cbData: DWORD(salt.count), pbData: salt.baseAddress)
                return body(&input, &entropy, &output)
            }
        }
        guard succeeded else { throw Refused(call: call, code: GetLastError()) }
        defer { LocalFree(output.pbData) }
        guard let result = output.pbData else { return Data() }
        return Data(bytes: result, count: Int(output.cbData))
    }
}
