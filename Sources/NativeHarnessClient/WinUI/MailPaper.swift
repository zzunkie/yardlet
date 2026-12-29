import Foundation

struct MailPaper: Equatable, Sendable {
    static let smallest = 64 * 1024

    let allowsRemoteContent: Bool
    let hasRemoteContent: Bool
    let document: Data

    private init(_ html: String, allowsRemoteContent: Bool, hasRemoteContent: Bool) {
        self.allowsRemoteContent = allowsRemoteContent
        self.hasRemoteContent = hasRemoteContent
        document = Data(MailHTMLDocument.page(html, allowsRemoteContent: allowsRemoteContent).utf8)
    }

    init(_ html: String, allowsRemoteContent: Bool) {
        self.init(html, allowsRemoteContent: allowsRemoteContent,
                  hasRemoteContent: allowsRemoteContent || MailHTMLDocument.hasRemoteContent(html))
    }

    static func isSmall(_ html: String) -> Bool { html.utf8.count <= smallest }

    static func reading(_ html: String, allowsRemoteContent: Bool) async throws -> MailPaper {
        let work = Task.detached(priority: .userInitiated) {
            let hasRemoteContent = allowsRemoteContent || MailHTMLDocument.hasRemoteContent(html)
            try Task.checkCancellation()
            return MailPaper(html, allowsRemoteContent: allowsRemoteContent, hasRemoteContent: hasRemoteContent)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}
