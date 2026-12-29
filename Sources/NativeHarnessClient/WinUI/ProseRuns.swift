import Foundation

struct ProseRuns: Equatable {
    struct Piece: Equatable {
        let text: String
        let shown: String
        let intent: InlinePresentationIntent?
        let link: URL?

        fileprivate func canBecome(_ next: Piece) -> Bool {
            intent == next.intent && (link == nil) == (next.link == nil)
        }
    }

    struct Change {
        let kept: Int
        let changed: Piece?
        let gone: Int
        let new: ArraySlice<Piece>
    }

    private(set) var pieces: [Piece] = []

    init() {}

    init(_ attributed: AttributedString, joins: Bool, after old: ProseRuns = ProseRuns(), target: (URL) -> URL?) {
        var before: UInt16?, isSame = true
        for run in attributed.runs {
            let text = String(attributed[run.range].characters)
            let last = isSame && pieces.count < old.pieces.count ? old.pieces[pieces.count] : nil
            pieces.append(Piece(text: text, shown: joins ? Self.joined(text, after: before, last: last) : text,
                                intent: run.inlinePresentationIntent, link: run.link.flatMap(target)))
            isSame = isSame && last?.text == text
            before = text.utf16.last ?? before
        }
    }

    var text: String { pieces.count == 1 ? pieces[0].text : pieces.map(\.text).joined() }

    var isJoined: Bool { pieces.contains { $0.shown.utf8.count != $0.text.utf8.count } }

    var plain: Piece? {
        guard pieces.count == 1, let piece = pieces.first, piece.intent == nil, piece.link == nil,
              !piece.text.contains(where: \.isNewline) else { return nil }
        return piece
    }

    mutating func show(_ next: ProseRuns) -> Change {
        let old = pieces, new = next.pieces
        pieces = new
        let same = zip(old, new).prefix { $0 == $1 }.count
        let after = zip(old.dropFirst(same).reversed(), new.dropFirst(same).reversed()).prefix { $0 == $1 }.count
        let changes = same < old.count - after && same < new.count - after && old[same].canBecome(new[same])
        let start = same + (changes ? 1 : 0)
        return Change(kept: same, changed: changes ? new[same] : nil, gone: old.count - after - start,
                      new: new[start..<(new.count - after)])
    }

    private static func joined(_ text: String, after before: UInt16?, last: Piece?) -> String {
        guard let last, let end = last.text.utf16.last,
              text.utf8.starts(with: last.text.utf8) else { return WholeWords.joined(text, after: before) }
        let rest = text.utf8.dropFirst(last.text.utf8.count)
        return rest.isEmpty ? last.shown : last.shown + WholeWords.joined(String(decoding: rest, as: UTF8.self), after: end)
    }
}
