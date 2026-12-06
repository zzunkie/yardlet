import CryptoKit
import Foundation

extension PersonalAgentDrafts {
    static let live = PersonalAgentDrafts(directory: FileManager.default.homeDirectoryForCurrentUser
        .appending(path: YardletProduct.storageDirectoryName).appending(path: "personal-agent-drafts"))

    convenience init(directory: URL) {
        self.init { binding in
            let key = SHA256.hash(data: try! JSONEncoder().encode(binding)).map { String(format: "%02x", $0) }.joined()
            return directory.appending(path: key + ".json")
        }
    }
}
