import Foundation

struct MailPrintDocument: Equatable, Sendable {
    struct Section: Equatable, Sendable {
        let sender: String
        let details: String
        let html: String
        let pictures: [String]
    }

    static let pictureLimit = 200
    static let margin = 42.0

    static var failure: MailFailure {
        MailFailure(kind: .unavailable, message: L10n.string("This message could not be printed."))
    }

    let title: String
    let account: String
    let sections: [Section]

    @MainActor
    init?(_ window: MailWindowState, _ center: MailboxCenter) {
        guard let thread = window.printable, let account = center.account(thread.summary.id.accountID) else { return nil }
        let role = window.readingRole(in: center)
        self.init(thread, account: account, messages: window.reading.openMessages(of: thread)) {
            window.reading.loadsPictures(in: $0, of: account.id, role: role, center)
        }
    }

    init(_ thread: MailThread, account: MailAccount, messages: [MailMessage], loadsPictures: (MailMessage) -> Bool) {
        title = MailText.subject(thread.summary.subject)
        self.account = "\(account.address) · \(account.serviceName)"
        sections = messages.map { message in
            let from = message.from.name.map { "\($0) <\(message.from.address)>" } ?? message.from.address
            let details = [message.isDraft ? L10n.string("Draft") : nil, MailText.recipients(of: message, me: nil),
                           MailText.messageTime(message.date)].compactMap { $0 }.joined(separator: " · ")
            guard let html = message.html, !html.isEmpty else {
                let text = "<div style=\"white-space:pre-wrap\">\(MailHTMLDocument.escaped(message.text))</div>"
                return Section(sender: from, details: details, html: text, pictures: [])
            }
            let body = Self.withoutSourceSets(MailHTMLDocument.withoutPageTags(html, allowsRemoteContent: false))
            return Section(sender: from, details: details, html: body, pictures: loadsPictures(message) ? Self.pictures(in: body) : [])
        }
    }

    var page: String {
        let bodies = sections.map { section in
            "<section><header><b>\(MailHTMLDocument.escaped(section.sender))</b><p>\(MailHTMLDocument.escaped(section.details))</p></header>"
                + "<div class=\"body\"></div></section>"
        }.joined()
        return """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta http-equiv="Content-Security-Policy" content="\(MailHTMLDocument.policy(allowsRemoteContent: false))">\
        <meta http-equiv="x-dns-prefetch-control" content="off">\
        <style>html,body{margin:0;background:#fff;color:#1d1d1f;-webkit-print-color-adjust:exact;\
        font:12px -apple-system,BlinkMacSystemFont,"Segoe UI","Malgun Gothic",sans-serif;overflow-wrap:anywhere}\
        h1{font-size:18px;margin:2px 0 14px}p{margin:2px 0 0;color:#6e6e73;font-size:11px}\
        section{border-top:1px solid #d2d2d7;padding:12px 0 16px}header{break-after:avoid;margin-bottom:12px}\
        </style></head><body><p>\(MailHTMLDocument.escaped(account))</p>\
        <h1>\(MailHTMLDocument.escaped(title))</h1>\(bodies)</body></html>
        """
    }

    static let fillScript = """
    const places = document.querySelectorAll('div.body');
    bodies.forEach((html, index) => {
      const root = places[index].attachShadow({mode: 'open'});
      root.innerHTML = '<style>:host{display:block;overflow:clip}img,table{max-width:100%!important;height:auto}</style>' + html;
    });
    const images = [...places].flatMap(place => [...place.shadowRoot.querySelectorAll('img')]);
    await Promise.all(images.map(image => image.decode().catch(() => {})));
    return places.length;
    """

    func bodies(with loaded: [String: String]) -> [String] {
        sections.map { section in
            Self.placing(loaded.filter { section.pictures.contains($0.key) }, in: section.html)
        }
    }

    var wanted: [String] {
        var seen: Set<String> = []
        return Array(sections.flatMap(\.pictures).filter { seen.insert($0).inserted }.prefix(Self.pictureLimit))
    }

    static func address(_ written: String) -> URL? {
        URL(string: written.replacingOccurrences(of: "&amp;", with: "&"))
    }

    static func dataURI(_ data: Data) -> String? {
        imageType([UInt8](data.prefix(12))).map { "data:\($0);base64,\(data.base64EncodedString())" }
    }

    private static func imageType(_ bytes: [UInt8]) -> String? {
        func holds(_ text: String, at place: Int) -> Bool { bytes.dropFirst(place).starts(with: Array(text.utf8)) }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if holds("GIF8", at: 0) { return "image/gif" }
        if holds("RIFF", at: 0), holds("WEBP", at: 8) { return "image/webp" }
        return holds("ftypavi", at: 4) ? "image/avif" : nil
    }

    private static let sources = [
        try! NSRegularExpression(pattern: #"(?:src|background)\s*=\s*(?:"\s*(https://[^"]+?)\s*"|'\s*(https://[^']+?)\s*'|(https://[^\s>"']+))"#,
                                 options: .caseInsensitive),
        try! NSRegularExpression(pattern: #"url\(\s*(?:"|'|&quot;|&#39;)?\s*(https://[^"')\s]+?)\s*(?:"|'|&quot;|&#39;)?\s*\)"#,
                                 options: .caseInsensitive),
    ]

    private static func places(in html: String) -> [NSRange] {
        let whole = NSRange(location: 0, length: (html as NSString).length)
        let found = sources.flatMap { $0.matches(in: html, range: whole) }.compactMap { match in
            (1..<match.numberOfRanges).map { match.range(at: $0) }.first { $0.location != NSNotFound }
        }
        var end = 0
        return found.sorted { ($0.location, -$0.length) < ($1.location, -$1.length) }.filter { range in
            guard range.location >= end else { return false }
            end = NSMaxRange(range)
            return true
        }
    }

    static func pictures(in html: String) -> [String] {
        let text = html as NSString
        var seen: Set<String> = []
        return places(in: html).map { text.substring(with: $0) }
            .filter { seen.insert($0).inserted }
    }

    static func placing(_ loaded: [String: String], in html: String) -> String {
        guard !loaded.isEmpty else { return html }
        let text = NSMutableString(string: html)
        for place in places(in: html).reversed() {
            if let picture = loaded[text.substring(with: place)] { text.replaceCharacters(in: place, with: picture) }
        }
        return text as String
    }

    private static func withoutSourceSets(_ html: String) -> String {
        html.replacingOccurrences(of: #"\ssrcset\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#, with: " ",
                                  options: [.regularExpression, .caseInsensitive])
    }
}
