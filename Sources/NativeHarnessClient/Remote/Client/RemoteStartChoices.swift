import Foundation

struct RemoteStartChoices: Codable, Equatable {
    var projectID: String?
    var harness: String?
    var picks: [String: String] = [:]
    var accountID: String?
    var worktree: Bool?

    init(projectID: String? = nil, harness: String? = nil, picks: [String: String] = [:], accountID: String? = nil,
         worktree: Bool? = nil) {
        self.projectID = projectID
        self.harness = harness
        self.picks = picks
        self.accountID = accountID
        self.worktree = worktree
    }

    init?(saved: String?) {
        guard let saved, let read = try? JSONDecoder().decode(Self.self, from: Data(saved.utf8)) else { return nil }
        self = read
    }

    var saved: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }
}
