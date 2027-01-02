import Foundation

enum FileLineEnding: String, Codable, Equatable, Sendable {
    case lf = "\n"
    case crlf = "\r\n"

    static func detect(base: String, mine: String, disk: String) -> Self {
        for sample in [base, mine, disk] {
            if sample.contains("\r\n") { return .crlf }
            if sample.contains("\n") { return .lf }
        }
        return .lf
    }
}

enum FileMergeChoice: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case mine
    case disk
    case both
}

struct FileMergeConflict: Identifiable, Equatable, Sendable {
    let id: Int
    let startLine: Int
    let endLine: Int
    let contextHeading: String?
    let baseLines: [String]
    let mineLines: [String]
    let diskLines: [String]

    var mineText: String { mineLines.joined(separator: "\n") }
    var diskText: String { diskLines.joined(separator: "\n") }
    var baseText: String { baseLines.joined(separator: "\n") }
}

struct FileThreeWayMergeResult: Equatable, Sendable {
    enum Segment: Equatable, Sendable {
        case resolved([String])
        case conflict(FileMergeConflict)
    }

    let segments: [Segment]
    let conflicts: [FileMergeConflict]
    let autoMergedCount: Int
    let lineEnding: FileLineEnding
    let trailingNewline: Bool
    let mineTrailingNewline: Bool
    let diskTrailingNewline: Bool

    var hasConflicts: Bool { !conflicts.isEmpty }

    func resolvedText(choices: [Int: FileMergeChoice] = [:]) -> String {
        var output: [String] = []
        for segment in segments {
            switch segment {
            case let .resolved(lines):
                output.append(contentsOf: lines)
            case let .conflict(conflict):
                switch choices[conflict.id] ?? .mine {
                case .mine:
                    output.append(contentsOf: conflict.mineLines)
                case .disk:
                    output.append(contentsOf: conflict.diskLines)
                case .both:
                    output.append(contentsOf: conflict.mineLines)
                    output.append(contentsOf: conflict.diskLines)
                }
            }
        }
        guard !output.isEmpty else { return "" }
        let endsWithNewline: Bool
        if case let .conflict(lastConflict)? = segments.last {
            switch choices[lastConflict.id] ?? .mine {
            case .mine:
                endsWithNewline = mineTrailingNewline
            case .disk:
                endsWithNewline = diskTrailingNewline
            case .both:
                if lastConflict.diskLines.isEmpty {
                    endsWithNewline = mineTrailingNewline
                } else if lastConflict.mineLines.isEmpty {
                    endsWithNewline = diskTrailingNewline
                } else {
                    endsWithNewline = diskTrailingNewline || mineTrailingNewline
                }
            }
        } else {
            endsWithNewline = trailingNewline
        }
        let joined = output.joined(separator: lineEnding.rawValue)
        return endsWithNewline ? joined + lineEnding.rawValue : joined
    }
}

enum FileThreeWayMerge {
    private struct EditHunk: Equatable {
        let baseStart: Int
        let baseEnd: Int
        let replacement: [String]
    }

    private static let exactDiffLineLimit = 4_000

    static func merge(base: String, mine: String, disk: String) -> FileThreeWayMergeResult {
        let lineEnding = FileLineEnding.detect(base: base, mine: mine, disk: disk)
        let normBase = normalize(base)
        let normMine = normalize(mine)
        let normDisk = normalize(disk)

        let baseTrailing = normBase.hasSuffix("\n")
        let mineTrailing = normMine.hasSuffix("\n")
        let diskTrailing = normDisk.hasSuffix("\n")
        let trailingNewline = mineTrailing == baseTrailing ? diskTrailing : mineTrailing

        if normMine == normDisk {
            let lines = splitLines(normMine)
            return FileThreeWayMergeResult(
                segments: [.resolved(lines)],
                conflicts: [],
                autoMergedCount: normMine == normBase ? 0 : 1,
                lineEnding: lineEnding,
                trailingNewline: trailingNewline,
                mineTrailingNewline: mineTrailing,
                diskTrailingNewline: diskTrailing
            )
        }
        if normMine == normBase {
            let lines = splitLines(normDisk)
            return FileThreeWayMergeResult(
                segments: [.resolved(lines)],
                conflicts: [],
                autoMergedCount: 1,
                lineEnding: lineEnding,
                trailingNewline: diskTrailing,
                mineTrailingNewline: mineTrailing,
                diskTrailingNewline: diskTrailing
            )
        }
        if normDisk == normBase {
            let lines = splitLines(normMine)
            return FileThreeWayMergeResult(
                segments: [.resolved(lines)],
                conflicts: [],
                autoMergedCount: 1,
                lineEnding: lineEnding,
                trailingNewline: mineTrailing,
                mineTrailingNewline: mineTrailing,
                diskTrailingNewline: diskTrailing
            )
        }

        let baseLines = splitLines(normBase)
        let mineLines = splitLines(normMine)
        let diskLines = splitLines(normDisk)

        let mineHunks = diffHunks(from: baseLines, to: mineLines)
        let diskHunks = diffHunks(from: baseLines, to: diskLines)

        var segments: [FileThreeWayMergeResult.Segment] = []
        var conflicts: [FileMergeConflict] = []
        var autoMerged = 0
        var basePos = 0
        var mi = 0
        var di = 0

        func appendResolved(_ lines: [String]) {
            guard !lines.isEmpty else { return }
            if case let .resolved(existing) = segments.last {
                segments[segments.count - 1] = .resolved(existing + lines)
            } else {
                segments.append(.resolved(lines))
            }
        }

        while mi < mineHunks.count || di < diskHunks.count {
            if mi < mineHunks.count && (di >= diskHunks.count || precedesWithoutOverlap(mineHunks[mi], diskHunks[di])) {
                let hunk = mineHunks[mi]
                appendResolved(Array(baseLines[basePos..<hunk.baseStart]))
                appendResolved(hunk.replacement)
                basePos = hunk.baseEnd
                mi += 1
                autoMerged += 1
            } else if di < diskHunks.count && (mi >= mineHunks.count || precedesWithoutOverlap(diskHunks[di], mineHunks[mi])) {
                let hunk = diskHunks[di]
                appendResolved(Array(baseLines[basePos..<hunk.baseStart]))
                appendResolved(hunk.replacement)
                basePos = hunk.baseEnd
                di += 1
                autoMerged += 1
            } else {
                var clusterStart = min(mineHunks[mi].baseStart, diskHunks[di].baseStart)
                var clusterEnd = max(mineHunks[mi].baseEnd, diskHunks[di].baseEnd)
                var clusterMine: [EditHunk] = []
                var clusterDisk: [EditHunk] = []

                while true {
                    var grew = false
                    while mi < mineHunks.count, overlaps(mineHunks[mi], start: clusterStart, end: clusterEnd) {
                        let hunk = mineHunks[mi]
                        clusterMine.append(hunk)
                        clusterStart = min(clusterStart, hunk.baseStart)
                        clusterEnd = max(clusterEnd, hunk.baseEnd)
                        mi += 1
                        grew = true
                    }
                    while di < diskHunks.count, overlaps(diskHunks[di], start: clusterStart, end: clusterEnd) {
                        let hunk = diskHunks[di]
                        clusterDisk.append(hunk)
                        clusterStart = min(clusterStart, hunk.baseStart)
                        clusterEnd = max(clusterEnd, hunk.baseEnd)
                        di += 1
                        grew = true
                    }
                    if !grew { break }
                }

                appendResolved(Array(baseLines[basePos..<clusterStart]))
                let mineSpan = apply(clusterMine, to: baseLines, range: clusterStart..<clusterEnd)
                let diskSpan = apply(clusterDisk, to: baseLines, range: clusterStart..<clusterEnd)
                if mineSpan == diskSpan {
                    appendResolved(mineSpan)
                    autoMerged += 1
                } else {
                    let conflict = FileMergeConflict(
                        id: conflicts.count,
                        startLine: clusterStart + 1,
                        endLine: max(clusterStart + 1, clusterEnd),
                        contextHeading: nearestHeading(in: baseLines, before: clusterStart),
                        baseLines: Array(baseLines[clusterStart..<clusterEnd]),
                        mineLines: mineSpan,
                        diskLines: diskSpan
                    )
                    conflicts.append(conflict)
                    segments.append(.conflict(conflict))
                }
                basePos = clusterEnd
            }
        }

        if basePos < baseLines.count {
            appendResolved(Array(baseLines[basePos..<baseLines.count]))
        }

        return FileThreeWayMergeResult(
            segments: segments,
            conflicts: conflicts,
            autoMergedCount: autoMerged,
            lineEnding: lineEnding,
            trailingNewline: trailingNewline,
            mineTrailingNewline: mineTrailing,
            diskTrailingNewline: diskTrailing
        )
    }

    private static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    private static func splitLines(_ normalized: String) -> [String] {
        guard !normalized.isEmpty else { return [] }
        let trimmed = normalized.hasSuffix("\n") ? String(normalized.dropLast()) : normalized
        return trimmed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private static func precedesWithoutOverlap(_ first: EditHunk, _ second: EditHunk) -> Bool {
        if first.baseStart == first.baseEnd && second.baseStart == second.baseEnd {
            return first.baseStart < second.baseStart
        }
        return first.baseEnd < second.baseStart || (first.baseEnd == second.baseStart && first.baseStart < first.baseEnd && second.baseStart < second.baseEnd)
    }

    private static func overlaps(_ hunk: EditHunk, start: Int, end: Int) -> Bool {
        if start == end {
            return hunk.baseStart <= start && start <= hunk.baseEnd
        }
        if hunk.baseStart == hunk.baseEnd {
            return start <= hunk.baseStart && hunk.baseStart <= end
        }
        return hunk.baseStart < end && start < hunk.baseEnd
    }

    private static func apply(_ hunks: [EditHunk], to base: [String], range: Range<Int>) -> [String] {
        var result: [String] = []
        var cursor = range.lowerBound
        for hunk in hunks {
            if hunk.baseStart > cursor {
                result.append(contentsOf: base[cursor..<hunk.baseStart])
            }
            result.append(contentsOf: hunk.replacement)
            cursor = hunk.baseEnd
        }
        if cursor < range.upperBound {
            result.append(contentsOf: base[cursor..<range.upperBound])
        }
        return result
    }

    private static func diffHunks(from base: [String], to target: [String]) -> [EditHunk] {
        let minCount = min(base.count, target.count)
        var prefix = 0
        while prefix < minCount, base[prefix] == target[prefix] { prefix += 1 }
        var suffix = 0
        while prefix + suffix < minCount, base[base.count - 1 - suffix] == target[target.count - 1 - suffix] {
            suffix += 1
        }
        let baseMid = Array(base[prefix..<(base.count - suffix)])
        let targetMid = Array(target[prefix..<(target.count - suffix)])
        guard !baseMid.isEmpty || !targetMid.isEmpty else { return [] }
        if baseMid.count + targetMid.count > exactDiffLineLimit {
            return [EditHunk(baseStart: prefix, baseEnd: base.count - suffix, replacement: targetMid)]
        }

        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in targetMid.difference(from: baseMid) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }

        var hunks: [EditHunk] = []
        var bi = 0
        var ti = 0
        while bi < baseMid.count || ti < targetMid.count {
            if bi < baseMid.count, ti < targetMid.count, !removed.contains(bi), !inserted.contains(ti) {
                bi += 1
                ti += 1
                continue
            }
            let startB = bi
            var replacement: [String] = []
            while (bi < baseMid.count && removed.contains(bi)) || (ti < targetMid.count && inserted.contains(ti)) {
                while bi < baseMid.count, removed.contains(bi) { bi += 1 }
                while ti < targetMid.count, inserted.contains(ti) {
                    replacement.append(targetMid[ti])
                    ti += 1
                }
            }
            hunks.append(EditHunk(baseStart: prefix + startB, baseEnd: prefix + bi, replacement: replacement))
        }
        return hunks
    }

    private static func nearestHeading(in lines: [String], before index: Int) -> String? {
        guard !lines.isEmpty else { return nil }
        var cursor = min(index, lines.count - 1)
        while cursor >= 0 {
            let trimmed = lines[cursor].trimmingCharacters(in: .whitespaces)
            let hashes = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
                let heading = trimmed.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces)
                if !heading.isEmpty { return heading }
            }
            cursor -= 1
        }
        return nil
    }
}
