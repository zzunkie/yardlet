import Foundation

enum CodexTranscriptSnapshotProjection {
    static let limit = 500

    private static let namespace = UUID(uuidString: "2BE580BD-82A6-4829-ABA1-E8C2A03B77FF")!

    static func turnEntryID(threadID: String, turnID: String) -> UUID {
        NameBasedUUID.make(namespace: namespace, name: [threadID, turnID].joined(separator: "\n"))
    }

    static func itemEntryID(threadID: String, turnID: String, itemID: String, occurrence: Int = 0) -> UUID {
        let item = occurrence == 0 ? itemID : "\(itemID)#\(occurrence)"
        return NameBasedUUID.make(namespace: namespace, name: [threadID, turnID, "item", item].joined(separator: "\n"))
    }

    static func errorEntryID(threadID: String, turnID: String) -> UUID {
        NameBasedUUID.make(namespace: namespace, name: [threadID, turnID, "error"].joined(separator: "\n"))
    }

    static func entries(from state: CodexTaskState) -> [TranscriptEntry] {
        guard let thread = state.thread else { return [] }
        var newestFirst: [TranscriptEntry] = []

        walk: for turn in thread.turns.reversed() {
            if let error = CodexTurnErrorPresentation(turn.error)?.text,
               !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                newestFirst.append(
                    TranscriptEntry(
                        id: errorEntryID(threadID: thread.id, turnID: turn.id),
                        createdAt: turn.completedAt ?? turn.startedAt ?? TranscriptEntry.unrecordedTime,
                        content: .error(message: error, recoverable: false)
                    )
                )
            }

            let names = EntryNames(turn: turn, threadID: thread.id)
            let firstRequestIndex = turn.items.firstIndex {
                if case .userMessage = $0.content { true } else { false }
            }
            let lastMessageIndex = turn.items.lastIndex {
                if case .agentMessage = $0.content { true } else { false }
            }
            for (index, item) in turn.items.enumerated().reversed() {
                guard newestFirst.count < limit else { break walk }
                let madeAt: Date? = switch item.content {
                case .agentMessage:
                    item.completedAt ?? item.startedAt ?? (index == lastMessageIndex ? turn.completedAt : nil)
                default:
                    item.startedAt ?? item.completedAt ?? (index == firstRequestIndex ? turn.startedAt : nil)
                }
                let createdAt = madeAt ?? TranscriptEntry.unrecordedTime

                switch item.content {
                case let .userMessage(message):
                    let sent = message.sentContent
                    let text = sent.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty || !sent.images.isEmpty, !CodexAsyncQuestionReply.isSkip(text) else { continue }
                    newestFirst.append(TranscriptEntry(id: names.id(at: index), createdAt: createdAt, content: .user(
                        text: text, images: sent.images.isEmpty ? nil : sent.images
                    )))

                case let .agentMessage(message):
                    let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    newestFirst.append(
                        TranscriptEntry(
                            id: names.id(at: index),
                            createdAt: createdAt,
                            content: .assistant(text: text, isStreaming: false)
                        )
                    )

                case let .plan(text):
                    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    newestFirst.append(TranscriptEntry(id: names.id(at: index), createdAt: createdAt, content: .plan(text)))

                default:
                    continue
                }
            }
            if newestFirst.count >= limit { break }
        }

        return Array(newestFirst.prefix(limit).reversed())
    }

    private struct EntryNames {
        let turn: CodexTurnState
        let threadID: String
        let opening: Int?
        let repeatsIDs: Bool

        init(turn: CodexTurnState, threadID: String) {
            self.turn = turn
            self.threadID = threadID
            repeatsIDs = Set(turn.items.map(\.id)).count != turn.items.count
            opening = turn.items.firstIndex { item in
                guard case let .userMessage(message) = item.content else { return false }
                let sent = message.sentContent
                return (!sent.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !sent.images.isEmpty)
                    && !CodexAsyncQuestionReply.isSkip(sent.text)
            }
        }

        func id(at index: Int) -> UUID {
            if index == opening { return turnEntryID(threadID: threadID, turnID: turn.id) }
            let itemID = turn.items[index].id
            let occurrence = repeatsIDs ? turn.items[..<index].lazy.filter { $0.id == itemID }.count : 0
            return itemEntryID(threadID: threadID, turnID: turn.id, itemID: itemID, occurrence: occurrence)
        }
    }
}
