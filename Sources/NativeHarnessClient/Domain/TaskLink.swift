import Foundation

enum TaskLink: Equatable, Sendable {
    case task(UUID)
    case claudeDesktopSession(String)
    case codexThread(String)
    case conversation(UUID)

    init?(_ url: URL) {
        if url.scheme == nil {
            guard url.path(percentEncoded: false).isEmpty, url.query == nil, let fragment = url.fragment(percentEncoded: false)
            else { return nil }
            if let id = UUID(uuidString: fragment) {
                self = .task(id)
            } else if fragment.wholeMatch(of: /local_[A-Za-z0-9-]{1,64}/) != nil {
                self = .claudeDesktopSession(fragment)
            } else {
                return nil
            }
            return
        }
        if Self.isConversation(url) {
            guard url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
                  ["", "/"].contains(url.path(percentEncoded: false)),
                  let host = url.host(percentEncoded: false), let id = UUID(uuidString: host) else { return nil }
            self = .conversation(id)
            return
        }
        guard url.scheme?.lowercased() == "codex", url.host()?.lowercased() == "threads",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let parts = url.path(percentEncoded: false).split(separator: "/")
        guard parts.count == 1, let id = parts.first.map(String.init),
              id.wholeMatch(of: /[A-Za-z0-9_-]{1,128}/) != nil else { return nil }
        self = .codexThread(id)
    }

    static func isConversation(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "conversation"
    }

    static func url(_ id: UUID) -> URL {
        URL(string: "#\(id.uuidString)")!
    }

    var outsideURL: URL? {
        if case let .codexThread(id) = self { return URL(string: "codex://threads/\(id)") }
        return nil
    }

    var opensElsewhere: Bool {
        if case .codexThread = self { return true }
        return false
    }
}
