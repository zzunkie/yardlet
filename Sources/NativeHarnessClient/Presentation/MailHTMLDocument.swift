import Foundation

enum MailHTMLDocument {
    static let pageExtensions: Set<String> = ["html", "htm", "xhtml", "xht", "shtml"]

    static func isPage(_ url: URL) -> Bool {
        pageExtensions.contains(url.pathExtension.lowercased())
    }

    static func html(of data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    static func hasRemoteContent(_ html: String) -> Bool {
        html.range(of: #"(src|background)\s*=\s*["']?\s*https?:"#, options: [.regularExpression, .caseInsensitive]) != nil
            || html.range(of: #"url\(\s*["']?https?:"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func policy(allowsRemoteContent: Bool) -> String {
        "default-src 'none'; base-uri 'none'; form-action 'none'; " + (allowsRemoteContent
            ? "img-src * data: cid:; style-src * 'unsafe-inline'; font-src * data:; media-src *"
            : "img-src data: cid:; style-src 'unsafe-inline'; font-src data:")
    }

    static func page(_ html: String, allowsRemoteContent: Bool) -> String {
        let refused = "base|meta|iframe" + (allowsRemoteContent ? "" : "|link")
        let body = html.replacingOccurrences(of: "<(\(refused))(?=[\\s/>])", with: "<param",
                                             options: [.regularExpression, .caseInsensitive])
        return """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta http-equiv="Content-Security-Policy" content="\(policy(allowsRemoteContent: allowsRemoteContent))">\
        <meta http-equiv="x-dns-prefetch-control" content="off">\
        <style>html,body{margin:0;padding:0;background:#fff;color:#1d1d1f;\
        font:14px -apple-system,BlinkMacSystemFont,"Segoe UI","Malgun Gothic",sans-serif;overflow-wrap:anywhere}\
        img,table{max-width:100%!important;height:auto}</style></head><body>\(body)</body></html>
        """
    }

    static func page(text: String) -> String {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return page("<div style=\"white-space:pre-wrap\">\(escaped)</div>", allowsRemoteContent: false)
    }
}
