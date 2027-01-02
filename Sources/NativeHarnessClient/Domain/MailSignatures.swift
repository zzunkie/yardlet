import Foundation

struct MailSignaturesStore {
    static let key = "Yardlet.mailSignatures"
    static let didChangeNotification = Notification.Name("Yardlet.mailSignaturesDidChange")

    let defaults: UserDefaults?

    static func normalized(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func load() -> [UUID: String] {
        guard let saved = defaults?.dictionary(forKey: Self.key) else { return [:] }
        var result: [UUID: String] = [:]
        for (rawID, value) in saved {
            guard let id = UUID(uuidString: rawID), let text = value as? String,
                  let normalized = Self.normalized(text) else { continue }
            result[id] = normalized
        }
        return result
    }

    func signature(for accountID: UUID) -> String? {
        load()[accountID]
    }

    func save(_ signatures: [UUID: String]) {
        guard let defaults else { return }
        let kept = signatures.compactMapValues(Self.normalized)
        if kept.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else {
            defaults.set(Dictionary(uniqueKeysWithValues: kept.map { ($0.key.uuidString, $0.value) }), forKey: Self.key)
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: defaults)
    }

    func setSignature(_ text: String, for accountID: UUID) {
        var current = load()
        current[accountID] = Self.normalized(text)
        save(current)
    }

    func forget(accountID: UUID) {
        var current = load()
        guard current.removeValue(forKey: accountID) != nil else { return }
        save(current)
    }

    func forget(except known: Set<UUID>) {
        let current = load()
        let kept = current.filter { known.contains($0.key) }
        guard kept.count != current.count else { return }
        save(kept)
    }
}

enum MailQuoteSplit {
    static func split(body: String, kind: MailComposition.Kind) -> (leading: String, quoted: String?) {
        guard kind != .new else { return (body, nil) }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        for (index, line) in lines.enumerated() {
            if line.hasPrefix("---------- ") && line.hasSuffix(" ----------") {
                return (lines[..<index].joined(separator: "\n"), lines[index...].joined(separator: "\n"))
            }
            if line.hasPrefix("> ") || line == ">" {
                let start = index > 0 && !lines[index - 1].trimmingCharacters(in: .whitespaces).isEmpty ? index - 1 : index
                return (lines[..<start].joined(separator: "\n"), lines[start...].joined(separator: "\n"))
            }
        }
        return (body, nil)
    }

    static func strippingQuotedTail(from body: String, kind: MailComposition.Kind) -> String {
        split(body: body, kind: kind).leading
    }
}

enum MailSignatureFormatter {
    static let separator = "-- "

    static func plainBlock(for signature: String) -> String {
        guard let clean = MailSignaturesStore.normalized(signature) else { return "" }
        return "\n\n\(separator)\n\(clean)"
    }

    static func htmlBlock(for signature: String) -> String {
        guard let clean = MailSignaturesStore.normalized(signature) else { return "" }
        let lines = clean
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { MailRichText.escapedHTML(String($0)) }
            .joined(separator: "<br>")
        return "<p><br></p><div>\(separator)<br>\(lines)</div>"
    }

    static func applying(_ signature: String?, to composition: MailComposition) -> MailComposition {
        var updated = removingAppliedSignature(from: composition)
        guard let clean = signature.flatMap(MailSignaturesStore.normalized) else {
            updated.appliedSignature = nil
            return updated
        }
        let block = plainBlock(for: clean)
        if updated.kind == .new {
            if updated.body.isEmpty {
                updated.body = block
            } else {
                updated.body += block
            }
        } else {
            let (rawLeading, quoted) = MailQuoteSplit.split(body: updated.body, kind: updated.kind)
            let leading = rawLeading.replacingOccurrences(of: #"\n+$"#, with: "", options: .regularExpression)
            if let quoted {
                updated.body = leading + block + "\n\n" + quoted
            } else {
                updated.body = leading.isEmpty ? block : leading + block
            }
        }
        if let html = updated.htmlBody {
            let htmlSig = htmlBlock(for: clean)
            if updated.kind == .new {
                updated.htmlBody = html + htmlSig
            } else if let quoteIndex = htmlQuoteInsertionIndex(in: html) {
                var next = html
                next.insert(contentsOf: htmlSig, at: quoteIndex)
                updated.htmlBody = next
            } else {
                updated.htmlBody = html + htmlSig
            }
        }
        updated.appliedSignature = clean
        return updated
    }

    private static func htmlQuoteInsertionIndex(in html: String) -> String.Index? {
        if let forwardRange = html.range(of: "<p>---------- ") {
            return forwardRange.lowerBound
        }
        guard let quoteRange = html.range(of: "<blockquote>", options: .caseInsensitive) else {
            return nil
        }
        let prefix = html[..<quoteRange.lowerBound]
        if let prevP = prefix.range(of: "<p>", options: .backwards),
           prefix[prevP.lowerBound...].hasSuffix("</p>"),
           !prefix[prevP.lowerBound...].contains("<br>") {
            return prevP.lowerBound
        }
        return quoteRange.lowerBound
    }

    static func removingAppliedSignature(from composition: MailComposition) -> MailComposition {
        var updated = composition
        guard let previous = updated.appliedSignature.flatMap(MailSignaturesStore.normalized) else {
            updated.appliedSignature = nil
            return updated
        }
        let block = plainBlock(for: previous)
        if updated.body.hasPrefix(block) {
            updated.body.removeFirst(block.count)
        } else if updated.body.hasSuffix(block) {
            updated.body.removeLast(block.count)
        } else if let range = updated.body.range(of: block) {
            updated.body.removeSubrange(range)
        }
        if var html = updated.htmlBody {
            let htmlSig = htmlBlock(for: previous)
            if let range = html.range(of: htmlSig) {
                html.removeSubrange(range)
                updated.htmlBody = html
            }
        }
        updated.appliedSignature = nil
        return updated
    }
}
