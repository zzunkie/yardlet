import Crypto
import Foundation

struct AppStoreConnectSigner: ES256Signing {
    func isPrivateKey(_ pem: String) -> Bool {
        (try? P256.Signing.PrivateKey(pemRepresentation: pem)) != nil
    }

    func sign(_ message: Data, withPrivateKey pem: String) throws -> Data {
        try P256.Signing.PrivateKey(pemRepresentation: pem).signature(for: message).rawRepresentation
    }
}
