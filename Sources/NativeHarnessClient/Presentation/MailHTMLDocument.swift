import Foundation

enum MailHTMLDocument {
    static let pageExtensions: Set<String> = ["html", "htm", "xhtml", "xht", "shtml"]
    static let pageTypes: Set<String> = ["text/html", "application/xhtml+xml"]
    static let archiveExtensions: Set<String> = ["webarchive", "mht", "mhtml"]
    static let archiveTypes: Set<String> = ["application/x-webarchive", "multipart/related"]
    static let messageExtensions: Set<String> = ["eml"]
    static let drawingExtensions: Set<String> = ["svg", "svgz"]
    static let drawingTypes: Set<String> = ["image/svg+xml"]

    static func isPage(_ url: URL, mimeType: String = "") -> Bool {
        pageExtensions.contains(url.pathExtension.lowercased()) || pageTypes.contains(baseType(mimeType))
    }

    static func isDrawing(_ url: URL, mimeType: String = "") -> Bool {
        drawingExtensions.contains(url.pathExtension.lowercased()) || drawingTypes.contains(baseType(mimeType))
    }

    static func isMessage(_ url: URL, mimeType: String = "") -> Bool {
        messageExtensions.contains(url.pathExtension.lowercased()) || MIMEMessage.messageTypes.contains(baseType(mimeType))
    }

    static func forbidsQuickLook(_ url: URL, mimeType: String = "") -> Bool {
        isPage(url, mimeType: mimeType) || isDrawing(url, mimeType: mimeType) || isMessage(url, mimeType: mimeType)
            || archiveExtensions.contains(url.pathExtension.lowercased()) || archiveTypes.contains(baseType(mimeType))
    }

    static func drawing(_ data: Data) -> String {
        "<img alt=\"\" style=\"display:block;max-width:100%;height:auto;margin:0 auto\" src=\"data:image/svg+xml;base64,"
            + data.base64EncodedString() + "\">"
    }

    private static func baseType(_ mimeType: String) -> String {
        mimeType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
    }

    static func html(of data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    static func hasRemoteContent(_ html: String) -> Bool {
        html.range(of: #"(src|background)\s*=\s*["']?\s*https?:"#, options: [.regularExpression, .caseInsensitive]) != nil
            || html.range(of: #"url\(\s*["']?https?:"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static let heightScript = """
    (() => { const e = document.documentElement, b = document.body;
    const h = Math.max(e.offsetHeight, b.offsetTop + Math.max(b.scrollHeight, b.offsetHeight));
    return e.scrollHeight > window.innerHeight + 0.5 ? Math.max(e.scrollHeight, h) : h; })()
    """

    static func policy(allowsRemoteContent: Bool) -> String {
        "default-src 'none'; base-uri 'none'; form-action 'none'; " + (allowsRemoteContent
            ? "img-src * data: cid:; style-src * 'unsafe-inline'; font-src * data:; media-src *"
            : "img-src data: cid:; style-src 'unsafe-inline'; font-src data:")
    }

    static func withoutPageTags(_ html: String, allowsRemoteContent: Bool) -> String {
        let refused = "base|meta|iframe" + (allowsRemoteContent ? "" : "|link")
        return html.replacingOccurrences(of: "<(\(refused))(?=[\\s/>])", with: "<param",
                                         options: [.regularExpression, .caseInsensitive])
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func page(_ html: String, allowsRemoteContent: Bool) -> String {
        let body = withoutPageTags(html, allowsRemoteContent: allowsRemoteContent)
        return """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta http-equiv="Content-Security-Policy" content="\(policy(allowsRemoteContent: allowsRemoteContent))">\
        <meta http-equiv="x-dns-prefetch-control" content="off">\
        <style>html,body{margin:0;padding:0;background:#fff;color:#1d1d1f;\
        font:14px -apple-system,BlinkMacSystemFont,"Segoe UI","Malgun Gothic",sans-serif;overflow-wrap:anywhere}\
        body{display:flow-root}img,table{max-width:100%!important;height:auto}</style></head><body>\(body)</body></html>
        """
    }

    static func page(text: String) -> String {
        page("<div style=\"white-space:pre-wrap\">\(escaped(text))</div>", allowsRemoteContent: false)
    }
}
