import Foundation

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

    func lineID(showing comment: DiffComment) -> Int? {
        guard comment.path == path else { return nil }
        return lines.first { $0.commentAnchor == comment.end }?.id
    }
}
