import Foundation

extension PersonalAgent {
    func name(of author: PersonalAgentMessage.Author) -> String {
        switch author {
        case .person: L10n.string("You")
        case .agent: name
        case let .other(name): name
        case .unknown: L10n.string("Unknown sender")
        }
    }
}

extension PersonalAgentUnread {
    var accessibilityName: String { L10n.string(self == .request ? "Needs your input" : "Unread") }
}

extension PersonalAgentDraftFile {
    var stateName: String? {
        switch state {
        case .queued, .uploading: L10n.string("Uploading")
        case .uploaded: nil
        case let .failed(failure): failure == .uploadInterrupted ? L10n.string("Not uploaded") : L10n.string("Upload failed")
        }
    }
}
