import Foundation

enum MailToolTrim: Int, Comparable, Sendable {
    case none, extras, labels

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var showsStatus: Bool { self < .extras }
    var showsWords: Bool { self < .labels }
}

enum MailThreadTool: Sendable {
    case notSpam, untrash
    case archive, read, star, openOriginal

    static func worded(in role: MailFolderRole, trim: MailToolTrim) -> MailThreadTool? {
        guard trim.showsWords else { return nil }
        switch role {
        case .spam: return .notSpam
        case .trash: return .untrash
        default: return nil
        }
    }

    static func symbols(in role: MailFolderRole, hasOriginal: Bool) -> [MailThreadTool] {
        (role == .inbox ? [.archive] : []) + [.read] + (role == .trash ? [] : [.star]) + (hasOriginal ? [.openOriginal] : [])
    }
}
