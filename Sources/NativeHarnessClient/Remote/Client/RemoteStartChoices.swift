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

    private struct Saved: Codable {
        let text: String
        let choices: RemoteStartChoices
    }

    init?(saved: String?, with text: String?) {
        guard let saved, let read = try? JSONDecoder().decode(Saved.self, from: Data(saved.utf8)), read.text == text
        else { return nil }
        self = read.choices
    }

    func saved(with text: String) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(Saved(text: text, choices: self))).map { String(decoding: $0, as: UTF8.self) }
    }
}
