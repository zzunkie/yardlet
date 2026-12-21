import Foundation

enum OAuthLoopbackRequest {
    static let callbackPath = "/callback"
    static let headLimit = 64 * 1024
    static let headEnd = Data("\r\n\r\n".utf8)

    struct Answer {
        var response: Data
        var callback: URL?
    }

    static func redirectURI(port: UInt16) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(callbackPath)")!
    }

    static func head(in buffer: Data) -> String? {
        guard let end = buffer.range(of: headEnd) else { return nil }
        return String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
    }

    static func answer(head: String, state: String) -> Answer {
        let parts = head.split(separator: "\r\n").first?.split(separator: " ") ?? []
        let target = parts.count >= 2 ? String(parts[1]) : ""
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
        guard parts.first == "GET", path == callbackPath, let url = URL(string: "http://127.0.0.1\(target)"),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.first(where: { $0.name == "state" })?.value == state else {
            return Answer(response: response(status: "404 Not Found", body: ""), callback: nil)
        }
        let failed = items.contains { $0.name == "error" }
        return Answer(response: response(status: "200 OK", body: page(failed: failed)), callback: url)
    }

    private static func response(status: String, body: String) -> Data {
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bytes.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + bytes
    }

    private static func page(failed: Bool) -> String {
        let title = failed ? L10n.string("Sign-in was not completed") : L10n.string("Connected to Yardlet")
        let detail = L10n.string("You can close this tab and return to Yardlet.")
        return """
            <!doctype html><html><head><meta charset="utf-8"><title>Yardlet</title>
            <style>body{font:15px -apple-system,system-ui,"Segoe UI",sans-serif;margin:18vh auto;max-width:28em;padding:0 16px;color:#1d1d1f}
            @media (prefers-color-scheme:dark){body{background:#1c1c1e;color:#f5f5f7}}h1{font-size:20px}</style></head>
            <body><h1>\(title)</h1><p>\(detail)</p></body></html>
            """
    }
}
