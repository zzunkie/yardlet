import Foundation

extension StringProtocol {
    var linesAtLineFeeds: [String] {
        utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    var withoutTrailingReturn: String {
        let text = String(self)
        return text.utf8.last == 0x0D ? String(decoding: text.utf8.dropLast(), as: UTF8.self) : text
    }
}
