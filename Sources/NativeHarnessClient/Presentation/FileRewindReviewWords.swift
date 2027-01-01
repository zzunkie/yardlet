import Foundation

extension FileRewindReview {
    static func nameAndFolder(_ path: String) -> (name: String, folder: String?) {
        guard let slash = path.lastIndex(where: { $0 == "/" || $0 == "\\" }), slash != path.startIndex else { return (path, nil) }
        return (String(path[path.index(after: slash)...]), String(path[..<slash]))
    }
}

extension FileRewindReview.File {
    var note: String {
        switch unselectedReason {
        case .changedAfterward: return L10n.string("Changed after this turn")
        case .anotherTaskRanAlongside: return L10n.string("Another task worked here too")
        case nil: break
        }
        switch action {
        case .restore: return L10n.string("Modified")
        case .remove: return L10n.string("Will be deleted")
        case .recreate: return L10n.string("Will come back")
        }
    }
}

extension RewindSkipReason {
    var words: String {
        switch self {
        case .symbolicLink: L10n.string("Symbolic link")
        case .outsideWorkspace: L10n.string("Outside the task folder")
        case .tooLargeNewFile, .tooLargeFile: L10n.string("Too large to keep")
        case .notAFile: L10n.string("Not a file")
        case .unreadable: L10n.string("Couldn't be read")
        case .outOfReach: L10n.string("In use or only online")
        case .harnessUnsupported: L10n.string("Changed by a command")
        }
    }
}
