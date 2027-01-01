import Foundation

enum WindowsMailKey: Equatable {
    case undo, pickAll, closeFolders, endPicking

    struct Place: Equatable {
        var isWriting = false
        var showsFile = false
        var showsFolders = false
        var isPicking = false
        var canUndo = false
        var isInField = false
        var isInWords = false
    }

    static func of(_ chord: WindowsKeyChord, at place: Place) -> WindowsMailKey? {
        guard !place.isInField else { return nil }
        switch chord {
        case .letter("Z"): return !place.isWriting && place.canUndo ? .undo : nil
        case .letter("A"): return !place.isWriting && !place.showsFile && !place.isInWords ? .pickAll : nil
        case WindowsKeyChord(WindowsKeyChord.escape):
            if place.showsFolders { return .closeFolders }
            return !place.showsFile && place.isPicking ? .endPicking : nil
        default: return nil
        }
    }
}

enum WindowsMailChoice: Hashable, CaseIterable {
    case notSpam, untrash, archive, delete, move, read, spam

    static func offered(by menu: MailThreadMenu) -> [WindowsMailChoice] {
        allCases.filter { choice in
            switch choice {
            case .notSpam: menu.notSpam
            case .untrash: menu.untrashes
            case .archive: menu.archives
            case .delete: menu.deletes
            case .move: menu.moves
            case .read: true
            case .spam: menu.reportsSpam
            }
        }
    }

    func title(in menu: MailThreadMenu) -> String {
        switch self {
        case .notSpam: L10n.string("Not spam")
        case .untrash: L10n.string("Put back")
        case .archive: L10n.string("Archive")
        case .delete: L10n.string("Delete")
        case .move: L10n.string("Move")
        case .read: L10n.string(menu.read ? "Mark as read" : "Mark as unread")
        case .spam: L10n.string("Spam")
        }
    }

    func change(in menu: MailThreadMenu) -> MailThreadChange? {
        switch self {
        case .notSpam: .notSpam
        case .untrash: .untrash
        case .archive: .archived
        case .delete: .trashed
        case .move: nil
        case .read: .read(menu.read)
        case .spam: .spam
        }
    }
}

enum WindowsMailFileRows {
    static func of(_ files: [MailAttachment], picturesFirst: Bool) -> [[Int]] {
        let places = Array(files.indices)
        guard picturesFirst else { return places.isEmpty ? [] : [places] }
        return [true, false].map { isPicture in
            places.filter { MailAttachmentFiles.showsPicture(files[$0]) == isPicture }
        }.filter { !$0.isEmpty }
    }
}

struct WindowsMailNoticeWords: Equatable {
    struct Undo: Equatable {
        let id: UUID
        let words: String
    }

    var failure: String?
    var undo: Undo?
    var isAboveReply = false

    @MainActor
    static func of(_ window: MailWindowState, in center: MailboxCenter) -> Self {
        var failure: String?
        if window.changeFailures > 0 {
            let count = L10n.counted(window.changeFailures, "%lld conversation could not be changed",
                                     "%lld conversations could not be changed")
            failure = [count, window.changeFailureReason].compactMap(\.self).joined(separator: ". ")
        }
        return Self(failure: failure, undo: center.undo.toast.map { Undo(id: $0.id, words: $0.words) },
                    isAboveReply: window.thread != nil && window.composition == nil && window.picks.keys.isEmpty
                        && window.attachments.shown == nil)
    }
}
