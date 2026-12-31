import Foundation

struct BotEgressRequest: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case tunnel
        case forward
    }

    static let headLimit = 16 * 1_024
    static let headEnd = Data("\r\n\r\n".utf8)

    var kind: Kind
    var host: String
    var port: Int
    var forwardedHead = Data()

    static func headLength(in buffer: Data) -> Int? {
        buffer.range(of: headEnd).map { $0.upperBound - buffer.startIndex }
    }

    static func parse(_ head: Data) -> BotEgressRequest? {
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        while lines.last?.isEmpty == true { lines.removeLast() }
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1.") else { return nil }
        let method = parts[0]
        guard !method.isEmpty, method.allSatisfy({ $0.isLetter && $0.isASCII && $0.isUppercase }) else { return nil }
        if method == "CONNECT" {
            guard let (host, port) = authority(parts[1], defaultPort: nil) else { return nil }
            return BotEgressRequest(kind: .tunnel, host: host, port: port)
        }
        guard let components = URLComponents(string: parts[1]), components.scheme?.lowercased() == "http",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil
        else { return nil }
        let port = components.port ?? 80
        var target = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery { target += "?" + query }
        let dropped: Set<String> = ["proxy-connection", "proxy-authorization", "connection", "keep-alive"]
        var headers = lines.dropFirst().filter { line in
            let name = line.split(separator: ":", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) }
            return !dropped.contains(name?.lowercased() ?? "")
        }
        headers.append("Connection: close")
        let rewritten = (["\(method) \(target) \(parts[2])"] + headers).joined(separator: "\r\n") + "\r\n\r\n"
        return BotEgressRequest(kind: .forward, host: host, port: port, forwardedHead: Data(rewritten.utf8))
    }

    static func authority(_ text: String, defaultPort: Int?) -> (String, Int)? {
        let host: Substring
        let portText: Substring?
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            host = text[text.index(after: text.startIndex)..<close]
            let rest = text[text.index(after: close)...]
            portText = rest.hasPrefix(":") ? rest.dropFirst() : (rest.isEmpty ? nil : "")
        } else {
            let pieces = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            host = pieces[0]
            portText = pieces.count == 2 ? pieces[1] : nil
        }
        guard !host.isEmpty, !host.contains(where: { $0.isWhitespace || $0 == "/" || $0 == "@" }) else { return nil }
        let port: Int? = if let portText { Int(portText) } else { defaultPort }
        guard let port, (1...65_535).contains(port) else { return nil }
        return (String(host), port)
    }

    static let established = Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8)

    static func refusal(_ status: Int, _ reason: String) -> Data {
        let titles = [400: "Bad Request", 403: "Forbidden", 502: "Bad Gateway"]
        let body = "Yardlet kept this bot from connecting: \(reason)\n"
        return Data(("HTTP/1.1 \(status) \(titles[status] ?? "Error")\r\nContent-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body).utf8)
    }
}
