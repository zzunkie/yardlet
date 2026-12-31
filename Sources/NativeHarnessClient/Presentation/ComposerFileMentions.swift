import Foundation
import Observation

struct ComposerMentionToken: Equatable, Sendable {
    let location: Int
    let length: Int
    let query: String
}

struct ComposerCaret: Equatable, Sendable {
    let text: String
    let selection: NSRange
}

enum ComposerMentions {
    static func token(in text: String, caret: ComposerCaret?) -> ComposerMentionToken? {
        guard let caret, caret.text.utf16.elementsEqual(text.utf16) else { return token(in: text, caret: nil as Int?) }
        guard caret.selection.length == 0 else { return nil }
        return token(in: text, caret: caret.selection.location)
    }

    static func token(in text: String, caret: Int?) -> ComposerMentionToken? {
        let value = text as NSString
        let caret = min(max(caret ?? value.length, 0), value.length)
        var start = caret
        while start > 0, !isWhitespace(value.character(at: start - 1)) { start -= 1 }
        var end = caret
        while end < value.length, !isWhitespace(value.character(at: end)) { end += 1 }
        guard caret > start, value.character(at: start) == unichar(UInt8(ascii: "@")) else { return nil }
        let word = value.substring(with: NSRange(location: start, length: end - start))
        return ComposerMentionToken(location: start, length: end - start, query: String(word.dropFirst()))
    }

    static func removing(_ token: ComposerMentionToken, from text: String) -> (text: String, caret: Int)? {
        let value = text as NSString
        var start = token.location, end = token.location + token.length
        guard start >= 0, end <= value.length,
              value.substring(with: NSRange(location: start, length: token.length)) == "@" + token.query else { return nil }
        if end < value.length, value.character(at: end) == unichar(UInt8(ascii: " ")) {
            end += 1
        } else if start > 0, value.character(at: start - 1) == unichar(UInt8(ascii: " ")) {
            start -= 1
        }
        return (value.replacingCharacters(in: NSRange(location: start, length: end - start), with: ""), start)
    }

    private static func isWhitespace(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}

@MainActor
@Observable
final class ComposerFileMentionSearch {
    private(set) var query: String?
    private(set) var matches: [WorkspaceFileMatch] = []
    private(set) var isSearching = false
    private(set) var failed = false
    private(set) var highlightedIndex = 0
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var roots: [URL] = []
    @ObservationIgnored private let index: WorkspaceFileSearchIndex
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private var waitingPress: (take: (WorkspaceFileMatch) -> Void, otherwise: () -> Void)?
    @ObservationIgnored private var wait: Task<Void, Never>?
    @ObservationIgnored private var hasWaited = false

    init(index: WorkspaceFileSearchIndex = .shared, patience: Duration = .seconds(1)) {
        self.index = index
        self.patience = patience
    }

    var highlightedMatch: WorkspaceFileMatch? {
        !isSearching && matches.indices.contains(highlightedIndex) ? matches[highlightedIndex] : nil
    }

    func update(query: String?, roots: [URL],
                search externalSearch: (@MainActor (String) async -> WorkspaceFileSearchResult)? = nil) {
        guard query != self.query || roots != self.roots else { return }
        search?.cancel()
        self.query = query
        self.roots = roots
        failed = false
        stopWaiting()
        hasWaited = false
        guard let query, !query.isEmpty, externalSearch != nil || !roots.isEmpty else {
            matches = []
            highlightedIndex = 0
            isSearching = false
            return
        }
        isSearching = true
        let index = index
        search = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            let result: WorkspaceFileSearchResult
            if let externalSearch { result = await externalSearch(query) }
            else { result = await index.search(query, in: roots) }
            guard !Task.isCancelled, let self, self.query == query else { return }
            matches = result.matches
            failed = result.failed
            highlightedIndex = 0
            isSearching = false
            guard let press = waitingPress else { return }
            stopWaiting()
            if let match = highlightedMatch { press.take(match) } else { press.otherwise() }
        }
    }

    func press(take: @escaping (WorkspaceFileMatch) -> Void, otherwise: @escaping () -> Void = {}) -> Bool {
        if let match = highlightedMatch {
            take(match)
            return true
        }
        guard isSearching, !hasWaited else { return false }
        waitingPress = (take, otherwise)
        guard wait == nil else { return true }
        let patience = patience
        wait = Task { [weak self] in
            try? await Task.sleep(for: patience)
            guard !Task.isCancelled, let self else { return }
            stopWaiting()
            hasWaited = true
        }
        return true
    }

    private func stopWaiting() {
        wait?.cancel()
        wait = nil
        waitingPress = nil
    }

    func moveHighlight(by offset: Int) {
        guard !matches.isEmpty else { return }
        highlightedIndex = (highlightedIndex + offset + matches.count) % matches.count
    }

    func highlight(at index: Int) {
        if matches.indices.contains(index) { highlightedIndex = index }
    }

    func highlight(_ match: WorkspaceFileMatch) {
        if let index = matches.firstIndex(of: match) { highlightedIndex = index }
    }

    func reset() {
        update(query: nil, roots: [])
    }
}
