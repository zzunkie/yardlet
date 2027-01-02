import Foundation

enum WindowsMailKey: Equatable {
    case undo, pickAll, print, closePrint, closeFolders, endPicking

    struct Place: Equatable {
        var isWriting = false
        var showsFile = false
        var showsFolders = false
        var isPicking = false
        var canUndo = false
        var canPrint = false
        var isPrinting = false
        var isInField = false
        var isInWords = false
    }

    static func of(_ chord: WindowsKeyChord, at place: Place) -> WindowsMailKey? {
        if place.isPrinting { return chord == WindowsKeyChord(WindowsKeyChord.escape) ? .closePrint : nil }
        if chord == .letter("P"), place.canPrint { return .print }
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

struct WindowsMailReading: Equatable {
    var loadsPictures = false
    var keepsSender = false
    var way: MailUnsubscribe.Way?
    var unsubscribing: MailReadingState.Unsubscribing?
    var isEnclosed = false

    @MainActor
    static func of(_ thread: MailThread, account: MailAccount, role: MailFolderRole?, in window: MailWindowState,
                   _ center: MailboxCenter) -> [String: Self] {
        let reading = window.reading
        return Dictionary(reading.openMessages(of: thread).map { message in
            let offers = MailReadingWords.offersUnsubscribe(message, me: account.address, role: role)
            return (message.id, Self(
                loadsPictures: reading.loadsPictures(in: message, of: account.id, role: role, center),
                keepsSender: center.keepsPictureSenders && MailReadingState.trustsSenders(in: role),
                way: offers ? message.unsubscribe?.way : nil,
                unsubscribing: reading.unsubscribing[message.id]))
        }, uniquingKeysWith: { first, _ in first })
    }
}

enum WindowsMailBar: Equatable {
    case offer(MailUnsubscribe.Way)
    case sending
    case done
    case failed(String, MailUnsubscribe.Way)
    case pictures(MailAddress, keepsSender: Bool)
    case blocked

    static func of(_ reading: WindowsMailReading, sender: MailAddress, hasPictures: Bool) -> [Self] {
        var bars: [Self] = []
        if let way = reading.way {
            switch reading.unsubscribing {
            case .sending?: bars.append(.sending)
            case .done?: bars.append(.done)
            case let .failed(reason)?: bars.append(.failed(reason, way))
            case nil: bars.append(.offer(way))
            }
        }
        if hasPictures, !reading.loadsPictures {
            bars.append(reading.isEnclosed ? .blocked : .pictures(sender, keepsSender: reading.keepsSender))
        }
        return bars
    }

    var words: String {
        switch self {
        case .offer: L10n.string("Looks like a promotion or newsletter")
        case .sending: L10n.string("Unsubscribing…")
        case .done: L10n.string("Unsubscribed")
        case let .failed(reason, _): reason
        case .pictures, .blocked: L10n.string("Images are blocked")
        }
    }

    static func news(_ bars: [Self], after before: [Self]) -> String? {
        bars.first { bar in
            guard !before.contains(bar) else { return false }
            return switch bar {
            case .sending, .done, .failed: true
            case .offer, .pictures, .blocked: false
            }
        }?.words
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
