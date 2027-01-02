import Foundation

struct HandoffRecord: Equatable, Sendable {
    enum Style: Equatable, Sendable {
        case words
        case reply
        case quote
        case note
    }

    struct Entry: Equatable, Sendable, Identifiable {
        let id: Int
        var style: Style
        var speaker: String?
        var text: String
    }

    struct Section: Equatable, Sendable, Identifiable {
        let id: Int
        var title: String?
        var entries: [Entry]
    }

    private(set) var sections: [Section] = []

    init(_ text: String) {
        let body = YardletContextEnvelope.parse(text)?.envelope.sections.map(\.body).joined(separator: "\n\n") ?? text
        for part in HandoffRecordReader.parts(of: body) {
            let entries = HandoffRecordReader.entries(of: part)
            guard !entries.isEmpty else { continue }
            sections.append(Section(id: sections.count, title: part.kind.flatMap(Self.title), entries: entries.enumerated().map {
                Entry(id: $0, style: $1.style, speaker: $1.speaker, text: $1.text)
            }))
        }
    }

    private static func title(of kind: ContextBundleSectionKind) -> String? {
        switch kind {
        case .initialRequest: L10n.string("First request")
        case .userInstructionsAndDecisions: L10n.string("Your messages")
        case .recentConversation: L10n.string("Recent conversation")
        case .changedFiles: L10n.string("Changed files")
        case .localArchiveSearchNote: L10n.string("Note to the AI")
        case .custom: nil
        }
    }
}
