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
        guard !head.contains(0), let text = String(data: head, encoding: .utf8), text.hasSuffix("\r\n\r\n") else {
            return nil
        }
        guard let body = String(data: head.dropLast(4), encoding: .utf8) else { return nil }
        let lines = body.components(separatedBy: "\r\n")
        guard !lines.contains(where: { $0.unicodeScalars.contains { $0 == "\r" || $0 == "\n" } }),
              let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[2] == "HTTP/1.1" || parts[2] == "HTTP/1.0" else { return nil }
        let method = parts[0]
        guard !method.isEmpty, method.allSatisfy({ $0.isASCII && $0.isLetter && $0.isUppercase }) else { return nil }
        var headers: [(name: String, line: String)] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = String(line[..<colon])
            guard !name.isEmpty, name.unicodeScalars.allSatisfy(isToken) else { return nil }
            headers.append((name.lowercased(), line))
        }
        if method == "CONNECT" {
            guard let (host, port) = authority(parts[1], defaultPort: nil) else { return nil }
            return BotEgressRequest(kind: .tunnel, host: host, port: port)
        }
        guard let components = URLComponents(string: parts[1]), components.scheme?.lowercased() == "http",
              let encodedHost = components.percentEncodedHost, !encodedHost.isEmpty, !encodedHost.contains("%"),
              let host = components.host, components.user == nil, components.password == nil
        else { return nil }
        let port = components.port ?? 80
        let named = { (wanted: String) in headers.filter { $0.name == wanted } }
        let hosts = named("host")
        guard hosts.count <= 1, named("content-length").count <= 1,
              named("content-length").isEmpty || named("transfer-encoding").isEmpty else { return nil }
        if let given = hosts.first.map({ value(of: $0.line) }) {
            guard let (givenHost, givenPort) = authority(given, defaultPort: 80),
                  BotEgressPolicy.normalized(givenHost) == BotEgressPolicy.normalized(host), givenPort == port
            else { return nil }
        }
        var dropped: Set<String> = ["proxy-connection", "proxy-authorization", "connection", "keep-alive", "host"]
        for connection in named("connection") {
            for token in value(of: connection.line).split(separator: ",") {
                dropped.insert(token.trimmingCharacters(in: .whitespaces).lowercased())
            }
        }
        var target = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        if let query = components.percentEncodedQuery { target += "?" + query }
        let authority = host.contains(":") ? "[\(host)]" : host
        let kept = headers.filter { !dropped.contains($0.name) }.map(\.line)
        let rewritten = (["\(method) \(target) \(parts[2])", "Host: " + (port == 80 ? authority : "\(authority):\(port)")]
            + kept + ["Connection: close"]).joined(separator: "\r\n") + "\r\n\r\n"
        return BotEgressRequest(kind: .forward, host: host, port: port, forwardedHead: Data(rewritten.utf8))
    }

    private static func value(of line: String) -> String {
        line.split(separator: ":", maxSplits: 1).dropFirst().first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    private static func isToken(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "!#$%&'*+-.^_`|~".unicodeScalars.contains(scalar))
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
