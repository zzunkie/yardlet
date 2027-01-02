import Foundation

enum MailAttachmentStage: Equatable {
    case asking
    case reading(Double?)
    case failed(String)
    case tooLarge
    case waiting
    case drawing(URL)
    case media(WorkspaceFileMedia)
    case page(URL)
    case message(URL)
    case quickLook(URL)
    case looking
    case unsupported

    init(_ fetch: MailAttachmentViewer.Fetch?, mimeType: String, drawsPreview: Bool?, readsMessages: Bool = false) {
        switch fetch {
        case let .ready(url)?:
            if MailHTMLDocument.isDrawing(url, mimeType: mimeType) {
                self = .drawing(url)
            } else if let media = WorkspaceFileMedia(url) {
                self = .media(media)
            } else if MailHTMLDocument.isPage(url, mimeType: mimeType) {
                self = .page(url)
            } else if readsMessages, MailHTMLDocument.isMessage(url, mimeType: mimeType) {
                self = .message(url)
            } else {
                self = drawsPreview.map { $0 ? .quickLook(url) : .unsupported } ?? .looking
            }
        case .asking?: self = .asking
        case let .reading(share)?: self = .reading(share)
        case let .failed(reason)?: self = .failed(reason)
        case .tooLarge?: self = .tooLarge
        case nil: self = .waiting
        }
    }

    var hasPrimaryAction: Bool {
        switch self {
        case .asking, .failed, .unsupported: true
        case .reading, .tooLarge, .waiting, .drawing, .media, .page, .message, .quickLook, .looking: false
        }
    }

    var isRead: Bool {
        switch self {
        case .drawing, .media, .page, .message, .quickLook, .looking, .unsupported: true
        case .asking, .reading, .failed, .tooLarge, .waiting: false
        }
    }
}

struct MailAttachmentHeader: Equatable {
    let opensElsewhere: Bool
    let savesProminently: Bool

    init(_ stage: MailAttachmentStage, isNewDesign: Bool) {
        let defers = isNewDesign && stage.hasPrimaryAction
        opensElsewhere = stage.isRead && !defers
        savesProminently = !defers
    }
}
