import Foundation

enum YardletSystemNotice: Equatable, Sendable {
    case browserHandoffDone(address: String?, title: String?)
    case browserHandoffDeclined
    case browserHandoffCodeEntered(site: String)
    case resumedAfterQuit
    case resumedAfterSleep
    case usageLimitReset
    case usageLimitSwitchedAccount
    case switchedAccount

    static let tag = "yardlet-system-notice"

    static let quitText = "The app was quit while you were working. Please continue from where you left off."
    static let sleepText = "My computer went to sleep while you were working. Please continue from where you left off."
    static let usageLimitResetText =
        "I hit my usage limit while you were working, but it has reset now. Please continue from where you left off."
    static let usageLimitSwitchedText =
        "I hit my usage limit while you were working, and I've switched to another account now. Please continue from where you left off."
    static let switchedAccountText = "I've switched to another account. Please continue from where you left off."

    private static let doneLead = "The person pressed Done in the browser tab you handed them with browser_handoff after "
        + "your turn had ended. The page is at "
    private static let unknownAddress = "an unknown address"
    private static let declinedText = "The person declined the browser_handoff you left after your turn ended. The tab is "
        + "as they left it."
    private static let codeLead = "Entered verification code from phone ("
    private static let codeTail = "). This was in the browser tab you handed them with browser_handoff, after your turn "
        + "had ended. "

    static let plainTexts: [String: YardletSystemNotice] = [
        quitText: .resumedAfterQuit,
        sleepText: .resumedAfterSleep,
        usageLimitResetText: .usageLimitReset,
        usageLimitSwitchedText: .usageLimitSwitchedAccount,
        switchedAccountText: .switchedAccount
    ]

    var text: String {
        switch self {
        case .resumedAfterQuit: Self.quitText
        case .resumedAfterSleep: Self.sleepText
        case .usageLimitReset: Self.usageLimitResetText
        case .usageLimitSwitchedAccount: Self.usageLimitSwitchedText
        case .switchedAccount: Self.switchedAccountText
        case .browserHandoffDone, .browserHandoffDeclined, .browserHandoffCodeEntered:
            "<\(Self.tag) kind=\"\(kind)\"\(attributes)>\n\(legacyText)\n</\(Self.tag)>"
        }
    }

    var label: String {
        switch self {
        case let .browserHandoffDone(address, _):
            address.flatMap(Self.host).map { L10n.format("Finished in browser · %@", $0) }
                ?? L10n.string("Finished in browser")
        case .browserHandoffDeclined: L10n.string("Declined browser request")
        case let .browserHandoffCodeEntered(site): L10n.format("Entered verification code · %@", site)
        case .resumedAfterQuit: L10n.string("Continued after Yardlet restarted")
        case .resumedAfterSleep: L10n.string("Continued after the computer woke")
        case .usageLimitReset: L10n.string("Continued after usage limit reset")
        case .usageLimitSwitchedAccount, .switchedAccount: L10n.string("Continued on another account")
        }
    }

    static func parse(_ text: String) -> YardletSystemNotice? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let notice = plainTexts[trimmed] { return notice }
        if trimmed.hasPrefix("<\(tag) ") { return envelope(trimmed) }
        return legacy(trimmed)
    }

    private var kind: String {
        switch self {
        case .browserHandoffDone: "browser-handoff-done"
        case .browserHandoffDeclined: "browser-handoff-declined"
        case .browserHandoffCodeEntered: "browser-handoff-code-entered"
        case .resumedAfterQuit, .resumedAfterSleep, .usageLimitReset, .usageLimitSwitchedAccount, .switchedAccount: ""
        }
    }

    private var attributes: String {
        switch self {
        case let .browserHandoffDone(address, title):
            (address.map { " address=\"\($0)\"" } ?? "") + (title.map { " title=\"\($0)\"" } ?? "")
        case let .browserHandoffCodeEntered(site): " site=\"\(site)\""
        default: ""
        }
    }

    private var legacyText: String {
        switch self {
        case let .browserHandoffDone(address, title):
            Self.doneLead + (address ?? Self.unknownAddress) + (title.map { " (“\($0)”)" } ?? "") + "."
        case .browserHandoffDeclined: Self.declinedText
        case let .browserHandoffCodeEntered(site): Self.codeLead + site + Self.codeTail + BrowserHandoffCode.enteredNote
        case .resumedAfterQuit, .resumedAfterSleep, .usageLimitReset, .usageLimitSwitchedAccount, .switchedAccount: text
        }
    }

    static func handoffDone(address: String?, title: String) -> YardletSystemNotice {
        let address = address.map(attribute).flatMap { $0.isEmpty ? nil : $0 }
        let title = address == nil ? nil : Optional(attribute(title)).flatMap { $0.isEmpty ? nil : $0 }
        return .browserHandoffDone(address: address, title: title)
    }

    static func handoffCodeEntered(_ site: String) -> YardletSystemNotice {
        .browserHandoffCodeEntered(site: attribute(site))
    }

    private static func envelope(_ text: String) -> YardletSystemNotice? {
        guard let headEnd = text.firstIndex(of: ">") else { return nil }
        let head = String(text[text.index(text.startIndex, offsetBy: tag.count + 2)..<headEnd])
        let notice: YardletSystemNotice? = switch value("kind", in: head) {
        case "browser-handoff-done": .browserHandoffDone(address: value("address", in: head), title: value("title", in: head))
        case "browser-handoff-declined": .browserHandoffDeclined
        case "browser-handoff-code-entered": value("site", in: head).map { .browserHandoffCodeEntered(site: $0) }
        default: nil
        }
        return notice?.text == text ? notice : nil
    }

    private static func legacy(_ text: String) -> YardletSystemNotice? {
        if text == declinedText { return .browserHandoffDeclined }
        if text.hasPrefix(doneLead), text.hasSuffix("."), !text.contains(where: \.isNewline) {
            var place = String(text.dropFirst(doneLead.count).dropLast())
            var title: String?
            if place.hasSuffix("”)"), let open = place.range(of: " (“", options: .backwards) {
                title = String(place[open.upperBound...].dropLast(2))
                place = String(place[..<open.lowerBound])
            }
            if place == unknownAddress { return title == nil ? .browserHandoffDone(address: nil, title: nil) : nil }
            guard isOneWord(place.replacingOccurrences(of: "[saved value]", with: "")) else { return nil }
            return .browserHandoffDone(address: place, title: title)
        }
        if text.hasPrefix(codeLead), let tail = text.range(of: codeTail), text[tail.upperBound...] == BrowserHandoffCode.enteredNote {
            let site = String(text[text.index(text.startIndex, offsetBy: codeLead.count)..<tail.lowerBound])
            return isOneWord(site) ? .browserHandoffCodeEntered(site: site) : nil
        }
        return nil
    }

    private static func isOneWord(_ value: String) -> Bool {
        !value.isEmpty && !value.contains(where: { $0.isWhitespace || $0.isNewline })
    }

    private static func value(_ name: String, in head: String) -> String? {
        let marker = " \(name)=\""
        guard let range = (" " + head).range(of: marker) else { return nil }
        let rest = (" " + head)[range.upperBound...]
        guard let close = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<close])
    }

    private static func attribute(_ value: String) -> String {
        String(value.unicodeScalars.map { scalar -> Character in
            switch scalar {
            case "\"", "<", ">": " "
            default: CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar)
                ? " " : Character(scalar)
            }
        }).trimmingCharacters(in: .whitespaces)
    }

    private static func host(_ address: String) -> String? {
        if let host = URL(string: address)?.host(percentEncoded: false), !host.isEmpty { return host }
        let start = address.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
        return start.isEmpty ? nil : start
    }
}

extension HarnessUserInput {
    init(_ notice: YardletSystemNotice) {
        self.init(text: notice.text)
    }
}

enum TaskDeliveryText: Equatable, Sendable {
    case taskMessage(TaskMessage)
    case systemNotice(YardletSystemNotice)
    case request(String)

    func text(for receiver: SessionRecord) -> String {
        switch self {
        case let .taskMessage(message): message.text(for: receiver)
        case let .systemNotice(notice): notice.text
        case let .request(text): text
        }
    }
}
