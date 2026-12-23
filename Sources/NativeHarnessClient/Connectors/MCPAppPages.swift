import Foundation

struct MCPAppPages: Sendable {
    let outerURL: URL
    let viewURL: URL
    private let html: String
    private let policy: String
    private let frames: String
    private let script: String?
    private let nonce = UUID().uuidString.lowercased()

    init(scheme: String, domain: String = "", html: String, policy: String, script: String? = nil) {
        let id = UUID().uuidString.lowercased(), viewID = UUID().uuidString.lowercased()
        outerURL = URL(string: "\(scheme)://host-\(id)\(domain)/")!
        viewURL = URL(string: "\(scheme)://view-\(viewID)\(domain)/")!
        frames = domain.isEmpty ? scheme + ":" : "\(scheme)://view-\(viewID)\(domain)"
        self.html = html
        self.policy = policy
        self.script = script
    }

    var hosts: Set<String> { Set([outerURL.host, viewURL.host].compactMap(\.self)) }

    func isOuter(_ url: URL?) -> Bool { Self.same(url, outerURL) }

    func isView(_ url: URL?) -> Bool { Self.same(url, viewURL) }

    private static func same(_ url: URL?, _ page: URL) -> Bool {
        guard let url else { return false }
        return url.scheme == page.scheme && url.host == page.host && (url.path.isEmpty || url.path == "/")
    }

    func answer(to url: URL?) -> (body: Data, headers: [String: String])? {
        if isOuter(url) { return (Data(outerDocument.utf8), Self.headers(outerPolicy)) }
        if isView(url) { return (Data(html.utf8), Self.headers(policy)) }
        return nil
    }

    private static func headers(_ policy: String) -> [String: String] {
        ["Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": policy, "Cache-Control": "no-store",
         "X-Content-Type-Options": "nosniff"]
    }

    private var outerPolicy: String {
        "default-src 'none'; style-src 'unsafe-inline'; frame-src \(frames); "
            + "script-src \(script == nil ? "'none'" : "'nonce-\(nonce)'"); object-src 'none'; base-uri 'none'; form-action 'none'"
    }

    private var outerDocument: String {
        """
        <!doctype html><html><head><meta charset="utf-8"><style>:root{color-scheme:light dark}\
        html,body{margin:0;padding:0;height:100%;background:transparent;overflow:hidden}iframe{display:block;border:0;\
        width:100%;height:100%;background:transparent;color-scheme:light dark}</style></head><body><iframe id="view" \
        sandbox="allow-scripts allow-same-origin" src="\(viewURL.absoluteString)"></iframe>\
        \(script.map { "<script nonce=\"\(nonce)\">\($0)</script>" } ?? "")</body></html>
        """
    }
}

extension MCPAppBridge {
    static func outerScript(receiver: String) -> String {
        """
        (() => {
          const frame = document.getElementById('view');
          if (!frame) { return; }
          window.addEventListener('message', (event) => {
            if (event.source !== frame.contentWindow) { return; }
            let text;
            try { text = JSON.stringify(event.data); } catch (error) { return; }
            if (typeof text !== 'string' || text.length > \(maximumMessageLength)) { return; }
            \(receiver).postMessage(text);
          });
        })();
        """
    }
}
