import Foundation
import Markdown

enum MarkdownReviewDiff {
    static let extensions: Set<String> = ["md", "markdown", "mdown", "mdx", "mkd"]

    static func isMarkdown(_ path: String) -> Bool {
        extensions.contains(URL(filePath: path).pathExtension.lowercased())
    }

    struct Place: Sendable {
        let scope: GitDiffScope
        let target: GitDiffTarget?
        let repository: URL
        let root: URL

        func loadID(of file: DiffFile, sections: [DiffFile]) -> String {
            "\(scope.rawValue)|\(String(describing: target))|\(file.path)|\(sections.hashValue)"
        }
    }

    static func outcome(
        of file: DiffFile, sections: [DiffFile], at place: Place, using reading: any GitDiffReading
    ) async -> Outcome {
        var new: String? = ""
        if let path = file.newPath, let url = file.url(in: place.root) {
            let revision: String? = switch place.target {
            case nil, .unstaged?: nil
            case .staged?: ""
            case let .commit(hash)?: hash
            case .branch?: "HEAD"
            }
            if let revision {
                new = try? await reading.fileText(workspaceURL: place.repository, revision: revision, path: path)
            } else {
                new = try? await reading.workingText(url)
            }
        }
        return await Task.detached(priority: .userInitiated) { [new] in
            outcome(new: new, sections: sections, afterTurn: place.scope == .lastTurn)
        }.value
    }

    static func oldText(new: String, sections: [DiffFile]) -> String? {
        var lines = Lines(new)
        for section in sections.reversed() {
            for hunk in hunks(of: section).reversed() {
                let start = hunk.newSide.isEmpty ? hunk.newStart : hunk.newStart - 1
                guard start >= 0, start + hunk.newSide.count <= lines.items.count,
                      Array(lines.items[start..<(start + hunk.newSide.count)]) == hunk.newSide else { return nil }
                lines.items.replaceSubrange(start..<(start + hunk.newSide.count), with: hunk.oldSide)
            }
        }
        return lines.text
    }

    private struct Hunk {
        let newStart: Int
        var oldSide: [String] = []
        var newSide: [String] = []
    }

    private static func hunks(of section: DiffFile) -> [Hunk] {
        var hunks: [Hunk] = []
        for line in section.lines {
            if line.kind != .hunkHeader, hunks.isEmpty { continue }
            switch line.kind {
            case .hunkHeader:
                guard let start = UnifiedDiffParser.hunkStart(line.text).1 else { continue }
                hunks.append(Hunk(newStart: start))
            case .context:
                hunks[hunks.count - 1].oldSide.append(words(of: line))
                hunks[hunks.count - 1].newSide.append(words(of: line))
            case .deletion:
                hunks[hunks.count - 1].oldSide.append(words(of: line))
            case .addition:
                hunks[hunks.count - 1].newSide.append(words(of: line))
            case .fileHeader, .metadata:
                continue
            }
        }
        return hunks
    }

    private static func words(of line: DiffLine) -> String {
        line.text.dropFirst().withoutTrailingReturn
    }

    private struct Lines {
        var items: [String]
        let endsWithNewline: Bool

        init(_ text: String) {
            var items = text.linesAtLineFeeds.map(\.withoutTrailingReturn)
            endsWithNewline = text.utf8.last == 0x0A || text.isEmpty
            if endsWithNewline { items.removeLast() }
            self.items = items
        }

        var text: String {
            items.isEmpty ? "" : items.joined(separator: "\n") + (endsWithNewline ? "\n" : "")
        }
    }

    enum Outcome: Equatable, Sendable {
        case rows([Row])
        case unavailable(String)
    }

    static func outcome(new: String?, sections: [DiffFile], afterTurn: Bool) -> Outcome {
        guard let new else { return .unavailable(L10n.string("This change can’t be shown rendered.")) }
        guard let old = oldText(new: new, sections: sections) else {
            return .unavailable(L10n.string(afterTurn
                ? "The file changed after this turn, so its change can’t be shown rendered."
                : "The file changed after this diff was read. Refresh to see it rendered."))
        }
        return .rows(rows(old: old, new: new))
    }

    enum Change: Equatable, Sendable {
        case unchanged, added, removed
    }

    struct Block: Identifiable, Equatable, Sendable {
        let id: Int
        let source: String
        let change: Change
    }

    enum Row: Identifiable, Equatable, Sendable {
        case block(Block)
        case unchanged(id: Int, blocks: [Block])

        var id: Int {
            switch self {
            case let .block(block): block.id
            case let .unchanged(id, _): id
            }
        }
    }

    static func rows(old: String, new: String, context: Int = 1) -> [Row] {
        let before = blocks(old)
        let after = blocks(new)
        var removed: Set<Int> = []
        var inserted: Set<Int> = []
        for change in after.map(comparable).difference(from: before.map(comparable)) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var merged: [(source: String, change: Change)] = []
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < before.count || newIndex < after.count {
            if oldIndex < before.count, removed.contains(oldIndex) {
                merged.append((before[oldIndex], .removed))
                oldIndex += 1
            } else if newIndex < after.count, inserted.contains(newIndex) {
                merged.append((after[newIndex], .added))
                newIndex += 1
            } else if newIndex < after.count {
                merged.append((after[newIndex], .unchanged))
                oldIndex += 1
                newIndex += 1
            } else {
                break
            }
        }
        let shown = Set(merged.indices.filter { merged[$0].change != .unchanged }.flatMap { index in
            max(0, index - context)...min(merged.count - 1, index + context)
        })
        var rows: [Row] = []
        var folded: [Block] = []
        for (index, block) in merged.enumerated() {
            let item = Block(id: index, source: block.source, change: block.change)
            if shown.contains(index) {
                if !folded.isEmpty { rows.append(.unchanged(id: folded[0].id, blocks: folded)) }
                folded = []
                rows.append(.block(item))
            } else {
                folded.append(item)
            }
        }
        if !folded.isEmpty { rows.append(.unchanged(id: folded[0].id, blocks: folded)) }
        return rows
    }

    static func blocks(_ source: String) -> [String] {
        TranscriptNesting.read(source, plain: [source]) { parsedBlocks(source) }
    }

    private static func parsedBlocks(_ source: String) -> [String] {
        let document = Document(parsing: source, options: [.disableSmartOpts])
        let lines = source.split(omittingEmptySubsequences: false) { $0 == "\r" || $0 == "\n" || $0 == "\r\n" }
        func text(_ range: SourceRange?) -> String? {
            guard let range else { return nil }
            let first = max(0, range.lowerBound.line - 1)
            let last = min(lines.count - 1, range.upperBound.line - 1)
            guard first <= last else { return nil }
            return lines[first...last].joined(separator: "\n")
        }
        var blocks: [String] = []
        for child in document.children {
            if let list = child as? OrderedList {
                for (offset, item) in list.listItems.enumerated() {
                    guard let source = text(item.range) else { continue }
                    blocks.append(renumbered(source, to: Int(list.startIndex) + offset))
                }
            } else if let list = child as? UnorderedList {
                blocks += list.listItems.compactMap { text($0.range) }
            } else if let source = text(child.range) {
                blocks.append(source)
            }
        }
        return blocks
    }

    private static func renumbered(_ item: String, to number: Int) -> String {
        guard let digits = item.firstRange(of: /^ {0,3}\d{1,9}(?=[.)])/) else { return item }
        let indent = item[digits].prefix { $0 == " " }
        return String(indent) + String(number) + String(item[digits.upperBound...])
    }

    private static func comparable(_ block: String) -> String {
        block.linesAtLineFeeds
            .map { $0.replacing(/[ \t\r]+$/, with: "") }
            .joined(separator: "\n")
    }
}
