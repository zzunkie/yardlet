import Foundation
import WinSDK

extension HarnessAccountBroker {
    static func antigravityCredentialState() -> AccountAuthState {
        switch WindowsCredential.exists("gemini:antigravity") {
        case true?: .signedIn
        case false?: .signedOut
        case nil: .unknown
        }
    }

    static func claudeCredentialItem(configDirectory: String?) -> String {
        let folder = configDirectory.map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude", directoryHint: .isDirectory)
        let file = folder.appending(path: ".credentials.json").path(percentEncoded: false)
        return FileManager.default.fileExists(atPath: file) ? "found" : "missing"
    }
}

extension WindowsCredential {
    static func exists(_ target: String) -> Bool? {
        target.withCString(encodedAs: UTF16.self) { target in
            var credential: PCREDENTIALW?
            guard CredReadW(target, DWORD(CRED_TYPE_GENERIC), 0, &credential) else {
                return GetLastError() == DWORD(ERROR_NOT_FOUND) ? false : nil
            }
            if let credential { CredFree(credential) }
            return true
        }
    }
}
