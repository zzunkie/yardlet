import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import YardletAgentTools

struct GraphAPI: Sendable {
    let base: URL
    let session: OAuthAPISession

    enum Failure: Error, Equatable, LocalizedError {
        case http(status: Int, message: String)
        case unreadableAnswer
        case invalidID(String)
        case foreignLink
        case tooLarge(bytes: Int, limit: Int)

        var errorDescription: String? {
            switch self {
            case .http(let status, let message): message.isEmpty ? ConnectionWords.status(status) : "\(message) (HTTP \(status))"
            case .unreadableAnswer: L10n.string("The server's answer couldn't be read.")
            case .invalidID(let id): "Not an ID Microsoft Graph takes: \(id)"
            case .foreignLink: "pageToken is not a Microsoft Graph page link from an earlier answer."
            case .tooLarge(let bytes, let limit): "The content is \(bytes) bytes, over the \(limit) a tool takes."
            }
        }
    }

    static func segment(_ id: String) throws -> String {
        guard !id.isEmpty, id != ".", id != "..", id.count <= 1_024,
              !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw Failure.invalidID(id) }
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return id.addingPercentEncoding(withAllowedCharacters: unreserved) ?? id
    }

    func get(_ path: [String], _ query: [URLQueryItem] = [], headers: [String: String] = [:],
             maximumBytes: Int? = nil) async throws -> ToolJSON {
        try await json("GET", url(path, query), body: nil, headers: headers, maximumBytes: maximumBytes)
    }

    func bytes(_ path: [String], maximumBytes: Int, progress: (@Sendable (Int) -> Void)? = nil) async throws -> Data {
        let (data, response) = try await send("GET", url(path, []), body: nil, headers: [:], maximumBytes: maximumBytes,
                                              progress: progress)
        try Self.checkStatus(data, response)
        return data
    }

    func get(page link: String, headers: [String: String] = [:]) async throws -> ToolJSON {
        guard let url = URL(string: link), url.scheme == base.scheme, url.host() == base.host(),
              url.port == base.port, url.path(percentEncoded: true).hasPrefix(base.path(percentEncoded: true))
        else { throw Failure.foreignLink }
        return try await json("GET", url, body: nil, headers: headers)
    }

    func post(_ path: [String], _ body: ToolJSON, headers: [String: String] = [:]) async throws -> ToolJSON {
        try await json("POST", url(path, []), body: body, headers: headers)
    }

    func patch(_ path: [String], _ body: ToolJSON, headers: [String: String] = [:]) async throws -> ToolJSON {
        try await json("PATCH", url(path, []), body: body, headers: headers)
    }

    func delete(_ path: [String]) async throws {
        _ = try await json("DELETE", url(path, []), body: nil, headers: [:])
    }

    static let batchLimit = 20

    func batch(_ requests: [(id: String, method: String, path: [String])]) async throws -> [String: Int] {
        var statuses: [String: Int] = [:]
        for start in stride(from: 0, to: requests.count, by: Self.batchLimit) {
            let slice = requests[start..<min(start + Self.batchLimit, requests.count)]
            let body = ToolJSON.object(["requests": .array(slice.map { request in
                .object(["id": .string(request.id), "method": .string(request.method),
                         "url": .string("/" + request.path.joined(separator: "/"))])
            })])
            let answer = try await post(["$batch"], body)
            for response in answer["responses"]?.arrayValue ?? [] {
                guard let id = response["id"]?.stringValue else { continue }
                switch response["status"] {
                case let .integer(status)?: statuses[id] = Int(status)
                case let .number(status)?: statuses[id] = Int(status)
                default: break
                }
            }
        }
        return statuses
    }

    func put(_ path: [String], _ query: [URLQueryItem], content: Data, contentType: String) async throws -> ToolJSON {
        let (data, response) = try await send("PUT", url(path, query), body: content,
                                              headers: ["Content-Type": contentType, "Accept": "application/json"])
        return try Self.decode(data, response)
    }

    func upload(_ content: Data, at offset: Int, of total: Int, to uploadURL: URL) async throws -> ToolJSON {
        let (data, response) = try await session.http.send(Self.request("PUT", uploadURL, body: content, headers: [
            "Content-Type": "application/octet-stream",
            "Content-Length": String(content.count),
            "Content-Range": "bytes \(offset)-\(offset + content.count - 1)/\(total)",
        ]))
        return try Self.decode(data, response)
    }

    func cancelUpload(_ uploadURL: URL) async {
        _ = try? await session.http.send(Self.request("DELETE", uploadURL, body: nil, headers: [:]))
    }

    private func json(_ method: String, _ url: URL, body: ToolJSON?, headers: [String: String],
                      maximumBytes: Int? = nil) async throws -> ToolJSON {
        var all = headers
        all["Accept"] = "application/json"
        let payload = try body.map { try JSONEncoder().encode($0) }
        if payload != nil { all["Content-Type"] = "application/json" }
        let (data, response) = try await send(method, url, body: payload, headers: all, maximumBytes: maximumBytes)
        return try Self.decode(data, response)
    }

    private func url(_ path: [String], _ query: [URLQueryItem]) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        var prefix = components.percentEncodedPath
        if !prefix.hasSuffix("/") { prefix += "/" }
        components.percentEncodedPath = prefix + path.joined(separator: "/")
        if !query.isEmpty {
            components.queryItems = query
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return components.url!
    }

    private func send(_ method: String, _ url: URL, body: Data?, headers: [String: String],
                      maximumBytes: Int? = nil, progress: (@Sendable (Int) -> Void)? = nil) async throws -> (Data, HTTPURLResponse) {
        try await session.send(maximumBytes: maximumBytes, progress: progress) { Self.request(method, url, body: body, headers: headers) }
    }

    private static func request(_ method: String, _ url: URL, body: Data?, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body
        return request
    }

    private static func checkStatus(_ data: Data, _ response: HTTPURLResponse) throws {
        guard (200..<300).contains(response.statusCode) else {
            let message = (try? JSONDecoder().decode(ToolJSON.self, from: data))?["error"]?["message"]?.stringValue ?? ""
            throw Failure.http(status: response.statusCode, message: message)
        }
    }

    private static func decode(_ data: Data, _ response: HTTPURLResponse) throws -> ToolJSON {
        try checkStatus(data, response)
        if data.isEmpty { return .object([:]) }
        guard let json = try? JSONDecoder().decode(ToolJSON.self, from: data) else { throw Failure.unreadableAnswer }
        return json
    }
}

enum GraphShape {
    static func person(_ recipient: ToolJSON?) -> ToolJSON? {
        guard let address = recipient?["emailAddress"]?["address"]?.stringValue else { return nil }
        let name = recipient?["emailAddress"]?["name"]?.stringValue
        return .string(name.map { $0.isEmpty || $0 == address ? address : "\($0) <\(address)>" } ?? address)
    }

    static func people(_ recipients: ToolJSON?) -> ToolJSON {
        .array((recipients?.arrayValue ?? []).compactMap(person))
    }

    static func recipients(_ addresses: [String], field: String) throws -> ToolJSON {
        .array(try addresses.map { address in
            let value = address.trimmingCharacters(in: .whitespaces)
            guard value.contains("@"), !value.contains(","),
                  !value.unicodeScalars.contains(where: { CharacterSet.newlines.contains($0) || CharacterSet.controlCharacters.contains($0) })
            else { throw ConnectorToolArguments.Problem.invalid("\(field) has an address Yardlet cannot send to: \(address)") }
            return .object(["emailAddress": .object(["address": .string(value)])])
        })
    }

    static func page(_ list: ToolJSON, key: String, _ transform: (ToolJSON) -> ToolJSON) -> ToolJSON {
        var result: [String: ToolJSON] = [key: .array((list["value"]?.arrayValue ?? []).map(transform))]
        if let next = list["@odata.nextLink"]?.stringValue { result["nextPageToken"] = .string(next) }
        return .object(result)
    }

    static func cut(_ text: String, _ limit: Int) -> (String, Bool) {
        text.count > limit ? (String(text.prefix(limit)), true) : (text, false)
    }
}
