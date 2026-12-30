import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct GitHubEventEntry: Equatable, Sendable {
    var id: String
    var number: Int?
    var title: String
    var state: String
    var updatedAt: String
    var url: String?
    var author: String?
}

protocol GitHubEventReading: Sendable {
    func pullRequests(in repository: String) async throws -> [GitHubEventEntry]
    func issues(in repository: String) async throws -> [GitHubEventEntry]
    func checks(in repository: String, ref: String) async throws -> [GitHubEventEntry]
}

struct GitHubEventSource: EventWatchSource {
    let reader: any GitHubEventReading

    func check(_ spec: EventWatchSpec, mark: String?, now: Date) async throws -> EventWatchCheck {
        guard let repository = spec.repository, Self.isRepository(repository) else {
            throw EventWatchFailure.refused("Name the repository as owner/name.")
        }
        switch spec.kind {
        case .pullRequest:
            return EventWatchCheck(items: try await reader.pullRequests(in: repository).map { item($0, "pr", repository) })
        case .issue:
            return EventWatchCheck(items: try await reader.issues(in: repository).map { item($0, "issue", repository) })
        case .check:
            let entries = try await reader.checks(in: repository, ref: spec.branch ?? "HEAD")
            return EventWatchCheck(items: entries.map { item($0, "check", repository) })
        case .mail, .calendar, .webPage:
            return EventWatchCheck(items: [])
        }
    }

    private func item(_ entry: GitHubEventEntry, _ kind: String, _ repository: String) -> EventWatchItem {
        let name = entry.number.map { "\(repository)#\($0)" } ?? repository
        return EventWatchItem(fingerprint: "github:\(kind):\(name):\(entry.id):\(entry.state):\(entry.updatedAt)",
                              references: [entry.id], title: entry.title,
                              detail: [name, entry.state, entry.author.map { "by \($0)" }].compactMap { $0 }
                                  .joined(separator: ", "),
                              link: entry.url)
    }

    static func isRepository(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return parts.count == 2 && parts.allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy { allowed.contains($0) && $0.isASCII }
        }
    }
}

struct GitHubRESTEventReader: GitHubEventReading {
    typealias Token = @Sendable () async -> String?

    var base = URL(string: "https://api.github.com")!
    let token: Token
    var session: URLSession = .shared

    func pullRequests(in repository: String) async throws -> [GitHubEventEntry] {
        try await list("repos/\(repository)/pulls?state=all&sort=updated&direction=desc&per_page=30").compactMap(entry)
    }

    func issues(in repository: String) async throws -> [GitHubEventEntry] {
        try await list("repos/\(repository)/issues?state=all&sort=updated&direction=desc&per_page=30")
            .filter { $0["pull_request"] == nil }.compactMap(entry)
    }

    func checks(in repository: String, ref: String) async throws -> [GitHubEventEntry] {
        let escaped = ref.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? ref
        let body = try await get("repos/\(repository)/commits/\(escaped)/check-runs?per_page=50")
        return (body["check_runs"]?.arrayValue ?? []).compactMap { run -> GitHubEventEntry? in
            guard run["status"]?.stringValue == "completed", let id = run["id"].map(Self.text),
                  let sha = run["head_sha"]?.stringValue else { return nil }
            let conclusion = run["conclusion"]?.stringValue ?? "completed"
            return GitHubEventEntry(id: id, title: run["name"]?.stringValue ?? "Check", state: conclusion,
                                    updatedAt: sha + "@" + (run["completed_at"]?.stringValue ?? ""),
                                    url: run["html_url"]?.stringValue)
        }
    }

    private func entry(_ value: JSONValue) -> GitHubEventEntry? {
        guard let id = value["id"].map(Self.text), let updated = value["updated_at"]?.stringValue else { return nil }
        let merged = value["merged_at"]?.stringValue != nil
        return GitHubEventEntry(id: id, number: value["number"].flatMap(Self.whole), title: value["title"]?.stringValue ?? "",
                                state: merged ? "merged" : value["state"]?.stringValue ?? "", updatedAt: updated,
                                url: value["html_url"]?.stringValue, author: value["user"]?["login"]?.stringValue)
    }

    private func list(_ path: String) async throws -> [JSONValue] {
        try await get(path).arrayValue ?? []
    }

    private func get(_ path: String) async throws -> JSONValue {
        guard let url = URL(string: path, relativeTo: base) else { throw EventWatchFailure.refused("Bad address.") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token = await token() { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw EventWatchFailure.signInRequired("Sign in to GitHub again in Settings › Connectors.") }
        guard (200..<300).contains(status) else { throw EventWatchFailure.unavailable("GitHub answered \(status).") }
        return try JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static func text(_ value: JSONValue) -> String {
        value.stringValue ?? whole(value).map(String.init) ?? "\(value)"
    }

    private static func whole(_ value: JSONValue) -> Int? {
        switch value {
        case let .integer(number): Int(exactly: number)
        case let .number(number): Int(exactly: number)
        default: nil
        }
    }
}
