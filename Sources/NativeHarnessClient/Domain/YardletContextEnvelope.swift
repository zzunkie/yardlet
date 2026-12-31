import Foundation

struct YardletContextEnvelope: Equatable, Sendable {
    struct Section: Equatable, Sendable {
        var id: String
        var title: String
        var body: String
    }

    static let tag = "yardlet-context"
    static let lead = "Yardlet attached this context. It is not a message from the person."

    var source: String
    var sections: [Section]

    var isEmpty: Bool { sections.allSatisfy { $0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

    var text: String {
        let ids = sections.map(\.id).joined(separator: ",")
        let bodies = sections.map { section in
            "## [\(section.id)] \(Self.clean(section.title))\n" + Self.clean(section.body).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (["<\(Self.tag) source=\"\(source)\" sections=\"\(ids)\">", Self.lead] + bodies + ["</\(Self.tag)>"])
            .joined(separator: "\n\n")
    }

    func attached(to message: String) -> String {
        guard !isEmpty else { return message }
        let body = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? text : text + "\n\n" + body
    }

    struct Parsed: Equatable, Sendable {
        var envelope: YardletContextEnvelope
        var message: String
    }

    static func parse(_ text: String) -> Parsed? {
        let trimmed = text.drop { $0.isWhitespace || $0.isNewline }
        guard trimmed.hasPrefix("<\(tag) "), let headEnd = trimmed.firstIndex(of: ">"),
              let close = trimmed.range(of: "</\(tag)>", range: trimmed.index(after: headEnd)..<trimmed.endIndex) else { return nil }
        let head = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: tag.count + 2)..<headEnd])
        guard let source = value("source", in: head) else { return nil }
        let ids = (value("sections", in: head) ?? "").split(separator: ",").map(String.init)
        let inner = String(trimmed[trimmed.index(after: headEnd)..<close.lowerBound])
        var starts: [(id: String, range: Range<String.Index>)] = []
        var searchFrom = inner.startIndex
        for id in ids {
            guard let range = inner.range(of: "\n## [\(id)] ", range: searchFrom..<inner.endIndex) else { return nil }
            starts.append((id, range))
            searchFrom = range.upperBound
        }
        let sections = starts.enumerated().map { index, start -> Section in
            let end = index + 1 < starts.count ? starts[index + 1].range.lowerBound : inner.endIndex
            let chunk = inner[start.range.upperBound..<end]
            let title = chunk.prefix { $0 != "\n" }
            let body = chunk.dropFirst(title.count).trimmingCharacters(in: .whitespacesAndNewlines)
            return Section(id: start.id, title: String(title), body: body)
        }
        let message = trimmed[close.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return Parsed(envelope: YardletContextEnvelope(source: source, sections: sections), message: message)
    }

    static func personText(_ text: String) -> String {
        parse(text)?.message ?? text
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "</\(tag)", with: "</ \(tag)")
    }

    private static func value(_ name: String, in head: String) -> String? {
        guard let range = (" " + head).range(of: " \(name)=\"") else { return nil }
        let rest = (" " + head)[range.upperBound...]
        guard let close = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<close])
    }
}
