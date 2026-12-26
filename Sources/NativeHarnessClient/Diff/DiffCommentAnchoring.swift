import Foundation

struct DiffLineSelection: Equatable, Sendable {
    var anchor: Int
    var extent: Int

    init(anchor: Int, extent: Int) {
        self.anchor = anchor
        self.extent = extent
    }

    init(line: Int) {
        self.init(anchor: line, extent: line)
    }

    var ids: ClosedRange<Int> { min(anchor, extent)...max(anchor, extent) }

    func moved(by step: Int) -> DiffLineSelection { DiffLineSelection(anchor: anchor + step, extent: extent + step) }

    static func choosing(_ line: Int, extending: Bool, from current: DiffLineSelection?) -> DiffLineSelection? {
        let single = DiffLineSelection(line: line)
        guard extending, let current else { return current == single ? nil : single }
        return DiffLineSelection(anchor: current.anchor, extent: line)
    }
}

extension DiffLine {
    var commentAnchor: DiffComment.Anchor? {
        switch kind {
        case .addition, .context: newLine.map { DiffComment.Anchor(side: .right, line: $0) }
        case .deletion: oldLine.map { DiffComment.Anchor(side: .left, line: $0) }
        case .fileHeader, .hunkHeader, .metadata: nil
        }
    }
}

extension DiffFile {
    func code(from first: Int, to last: Int) -> String {
        let range = min(first, last)...max(first, last)
        return lines.filter { range.contains($0.id) && $0.commentAnchor != nil }
            .map { String($0.text.dropFirst()) }
            .joined(separator: "\n")
    }

    func hunk(containing lineID: Int) -> String? {
        guard let index = lines.firstIndex(where: { $0.id == lineID }),
              let start = lines[...index].lastIndex(where: { $0.kind == .hunkHeader }) else { return nil }
        let end = lines[(start + 1)...].firstIndex { $0.kind == .hunkHeader || $0.kind == .fileHeader } ?? lines.endIndex
        return lines[start..<end].map(\.text).joined(separator: "\n") + "\n"
    }

    var diffText: String { lines.map(\.text).joined(separator: "\n") + "\n" }

    var shownLines: [DiffLine] {
        guard !isUnreadable else {
            return [DiffLine(id: id, kind: .metadata, text: HostWords.unreadableFile)]
        }
        return lines.filter { $0.kind != .fileHeader && !$0.text.hasPrefix("index ") }
    }

    func url(in root: URL) -> URL? {
        newPath.map { PathRules.current.isRelative($0) ? root.appending(path: $0) : URL(filePath: $0) }
            .flatMap { WorkspaceFileLocation.isHere($0, from: [root]) ? $0 : nil }
    }

    static func url(_ file: URL, line: Int?) -> URL {
        guard let line, var components = URLComponents(url: file, resolvingAgainstBaseURL: false) else { return file }
        components.fragment = "L\(line)"
        return components.url ?? file
    }

    func commentRange(from first: Int, to last: Int) -> (start: DiffComment.Anchor, end: DiffComment.Anchor)? {
        guard let firstIndex = lines.firstIndex(where: { $0.id == first }),
              let lastIndex = lines.firstIndex(where: { $0.id == last }),
              let firstAnchor = lines[firstIndex].commentAnchor,
              let lastAnchor = lines[lastIndex].commentAnchor else { return nil }
        return firstIndex <= lastIndex
            ? DiffComment.range(from: firstAnchor, to: lastAnchor)
            : DiffComment.range(from: lastAnchor, to: firstAnchor)
    }

    func comment(from first: Int, to last: Int, workspaceRoot: String?, body: String) -> DiffComment? {
        guard let range = commentRange(from: first, to: last) else { return nil }
        return DiffComment(path: path, workspaceRoot: workspaceRoot, start: range.start, end: range.end,
                           diffHunk: hunkExcerpt(from: first, to: last), body: body)
    }

    func hunkExcerpt(from first: Int, to last: Int) -> String? {
        guard let firstIndex = lines.firstIndex(where: { $0.id == first }),
              let lastIndex = lines.firstIndex(where: { $0.id == last }) else { return nil }
        let low = min(firstIndex, lastIndex), high = max(firstIndex, lastIndex)
        let headers = lines.indices.filter { lines[$0].kind == .hunkHeader }
        guard let start = headers.last(where: { $0 <= low }) else { return nil }
        let end = headers.first(where: { $0 > high }) ?? lines.endIndex
        let quoted = lines[start..<end].compactMap { line -> String? in
            switch line.kind {
            case .hunkHeader, .addition, .deletion, .context:
                line.text.hasSuffix("\r") ? String(line.text.dropLast()) : line.text
            case .fileHeader, .metadata:
                nil
            }
        }
        return quoted.joined(separator: "\n")
    }

    func lineIDs(showing comments: [DiffComment], under root: String) -> [Int: [DiffComment]] {
        var shown: [Int: [DiffComment]] = [:]
        for comment in comments where comment.workspaceRoot == root {
            if let line = lineID(showing: comment) { shown[line, default: []].append(comment) }
        }
        return shown
    }

    func lineID(showing comment: DiffComment) -> Int? {
        guard comment.path == path else { return nil }
        return lines.first { $0.commentAnchor == comment.end }?.id
    }

    func lineID(nearest comment: DiffComment) -> Int? {
        let number = comment.end.side == .right ? \DiffLine.newLine : \DiffLine.oldLine
        return lineID(showing: comment) ?? lines.last { ($0[keyPath: number] ?? .max) <= comment.end.line }?.id
    }

    func selection(showing comment: DiffComment) -> DiffLineSelection? {
        guard let end = lineID(showing: comment),
              let start = lines.first(where: { $0.commentAnchor == comment.start })?.id else { return nil }
        return DiffLineSelection(anchor: start, extent: end)
    }

    func step(from previous: DiffFile) -> Int? {
        let old = previous.shownLines, new = shownLines
        guard old.map(\.text) == new.map(\.text), let first = old.first, let moved = new.first else { return nil }
        return moved.id - first.id
    }
}
