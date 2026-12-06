import Foundation

enum ConversationFileChangeProjection {

    static func row(
        for diff: HarnessActivityDiff,
        phase: ConversationItemPhase,
        workspaceURL: URL?
    ) -> CodexFileChangeCardProjection.Row {
        let (status, isTurnFinished): (String, Bool) = switch phase {
        case .running: ("inProgress", false)
        case .stopped: ("inProgress", true)
        case .completed: ("completed", true)
        case .failed: ("failed", true)
        }
        if let change = hunkChange(for: diff),
           let row = CodexFileChangeCardProjection.rows(
               for: CodexFileChangeItem(changes: [change], status: status),
               isTurnFinished: isTurnFinished, workspaceURL: workspaceURL
           ).first {
            return row
        }

        let kind: CodexFileChangeCardProjection.Kind
        let counts: CodexFileChangeCardProjection.LineCounts?
        let availability: CodexFileChangeCardProjection.PreviewAvailability
        let size = textSize(of: diff)
        let withinLimit = size <= CodexFileChangeCardProjection.fileByteLimit
        switch (diff.oldText, diff.newText) {
        case _ where diff.edits != nil:
            kind = .update
            availability = withinLimit ? .available : .tooLarge
            counts = withinLimit ? editLineCounts(diff.replacements) : nil
        case let (old?, new?):
            kind = .update
            availability = withinLimit ? .available : .tooLarge
            counts = withinLimit ? updateLineCounts(old: old, new: new) : nil
        case let (nil, new?):
            kind = .add
            availability = withinLimit ? .available : .tooLarge
            if withinLimit {
                let additions = PermissionRequestPreviewProjection.lineCount(new)
                counts = additions == 0 ? nil : CodexFileChangeCardProjection.LineCounts(additions: additions, deletions: 0)
            } else {
                counts = nil
            }
        case let (old?, nil):
            kind = .delete
            availability = withinLimit ? .available : .tooLarge
            if withinLimit {
                let deletions = PermissionRequestPreviewProjection.lineCount(old)
                counts = deletions == 0 ? nil : CodexFileChangeCardProjection.LineCounts(additions: 0, deletions: deletions)
            } else {
                counts = nil
            }
        case (nil, nil):
            kind = .update
            availability = .missing
            counts = nil
        }
        let displayPath = CodexFileChangeDiff.displayPath(diff.path, workspaceURL: workspaceURL)
        return CodexFileChangeCardProjection.Row(
            id: diff.path,
            change: .object(["path": .string(diff.path), "kind": .object(["type": .string(kindName(kind))])]),
            displayPath: displayPath,
            fileName: URL(filePath: displayPath).lastPathComponent,
            kind: kind,
            state: CodexFileChangeCardProjection.state(for: status, isTurnFinished: isTurnFinished),
            lineCounts: counts,
            preview: availability,
            fileURL: workspaceURL.flatMap { CodexFileChangeCardProjection.openableURL(for: diff.path, workspaceURL: $0) },
            deferredTextDiff: availability == .available ? diff : nil
        )
    }

    static func preview(for diff: HarnessActivityDiff) -> CodexFileChangeCardProjection.Preview {
        guard textSize(of: diff) <= CodexFileChangeCardProjection.fileByteLimit else { return .empty }
        let lines: PermissionRequestPreviewProjection.Diff?
        switch (diff.oldText, diff.newText) {
        case _ where diff.edits != nil:
            lines = PermissionRequestPreviewProjection.diff(edits: diff.replacements.map { edit in
                PermissionEditPreview(oldText: whole(edit.oldText ?? ""), newText: whole(edit.newText ?? ""),
                                      replacesAll: false)
            })
        case let (old?, new?):
            lines = PermissionRequestPreviewProjection.diff(
                edits: [PermissionEditPreview(oldText: whole(old), newText: whole(new), replacesAll: false)]
            )
        case let (nil, new?):
            lines = PermissionRequestPreviewProjection.content(whole(new))
        case let (old?, nil):
            lines = PermissionRequestPreviewProjection.diff(
                edits: [PermissionEditPreview(oldText: whole(old), newText: whole(""), replacesAll: false)]
            )
        case (nil, nil):
            lines = nil
        }
        guard let lines else { return .empty }
        return CodexFileChangeCardProjection.Preview(
            lines: lines.lines, hiddenLineCount: lines.hiddenLineCount, firstChangedLine: nil
        )
    }

    private static func textSize(of diff: HarnessActivityDiff) -> Int {
        diff.replacements.reduce(0) { $0 + ($1.oldText?.utf8.count ?? 0) + ($1.newText?.utf8.count ?? 0) }
    }

    private static func editLineCounts(_ edits: [HarnessActivityDiff.Edit]) -> CodexFileChangeCardProjection.LineCounts? {
        var additions = 0
        var deletions = 0
        for edit in edits {
            guard let counts = updateLineCounts(old: edit.oldText ?? "", new: edit.newText ?? "") else { continue }
            additions += counts.additions
            deletions += counts.deletions
        }
        return additions == 0 && deletions == 0 ? nil
            : CodexFileChangeCardProjection.LineCounts(additions: additions, deletions: deletions)
    }

    private static func updateLineCounts(old: String, new: String) -> CodexFileChangeCardProjection.LineCounts? {
        guard old != new else { return nil }
        let (oldMiddle, newMiddle) = trimmedChangedMiddle(old: old, new: new)
        let oldLines = PermissionRequestPreviewProjection.lines(oldMiddle)
        let newLines = PermissionRequestPreviewProjection.lines(newMiddle)
        let minCount = min(oldLines.count, newLines.count)
        var prefix = 0
        while prefix < minCount, oldLines[prefix] == newLines[prefix] {
            prefix += 1
        }
        var suffix = 0
        while prefix + suffix < minCount, oldLines[oldLines.count - 1 - suffix] == newLines[newLines.count - 1 - suffix] {
            suffix += 1
        }
        let oldTrimmed = Array(oldLines[prefix..<(oldLines.count - suffix)])
        let newTrimmed = Array(newLines[prefix..<(newLines.count - suffix)])
        guard !oldTrimmed.isEmpty || !newTrimmed.isEmpty else { return nil }
        let additions: Int
        let deletions: Int
        if oldTrimmed.count + newTrimmed.count > PermissionRequestPreviewProjection.maxDiffLines {
            additions = newTrimmed.count
            deletions = oldTrimmed.count
        } else {
            var adds = 0
            var dels = 0
            for change in newTrimmed.difference(from: oldTrimmed) {
                switch change {
                case .insert: adds += 1
                case .remove: dels += 1
                }
            }
            additions = adds
            deletions = dels
        }
        guard additions > 0 || deletions > 0 else { return nil }
        return CodexFileChangeCardProjection.LineCounts(additions: additions, deletions: deletions)
    }

    private static func trimmedChangedMiddle(old: String, new: String) -> (String, String) {
        let oldBytes = Array(old.utf8)
        let newBytes = Array(new.utf8)
        let minLen = min(oldBytes.count, newBytes.count)

        var prefixMatch = 0
        var prefixLineStart = 0
        while prefixMatch < minLen, oldBytes[prefixMatch] == newBytes[prefixMatch] {
            let byte = oldBytes[prefixMatch]
            if byte == 0x0A {
                prefixLineStart = prefixMatch + 1
            } else if byte == 0x0D {
                let oldHasLF = prefixMatch + 1 < oldBytes.count && oldBytes[prefixMatch + 1] == 0x0A
                let newHasLF = prefixMatch + 1 < newBytes.count && newBytes[prefixMatch + 1] == 0x0A
                if !oldHasLF && !newHasLF {
                    prefixLineStart = prefixMatch + 1
                }
            }
            prefixMatch += 1
        }

        var oldEnd = oldBytes.count
        var newEnd = newBytes.count
        var oldSuffixLineEnd = oldEnd
        var newSuffixLineEnd = newEnd
        while oldEnd > prefixLineStart, newEnd > prefixLineStart, oldBytes[oldEnd - 1] == newBytes[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
            let byte = oldBytes[oldEnd]
            if byte == 0x0A {
                oldSuffixLineEnd = oldEnd + 1
                newSuffixLineEnd = newEnd + 1
            } else if byte == 0x0D {
                let oldHasLF = oldEnd + 1 < oldBytes.count && oldBytes[oldEnd + 1] == 0x0A
                let newHasLF = newEnd + 1 < newBytes.count && newBytes[newEnd + 1] == 0x0A
                if !oldHasLF && !newHasLF {
                    oldSuffixLineEnd = oldEnd + 1
                    newSuffixLineEnd = newEnd + 1
                }
            }
        }
        let safeOldEnd = max(prefixLineStart, oldSuffixLineEnd)
        let safeNewEnd = max(prefixLineStart, newSuffixLineEnd)
        let oldMid = String(decoding: oldBytes[prefixLineStart..<safeOldEnd], as: UTF8.self)
        let newMid = String(decoding: newBytes[prefixLineStart..<safeNewEnd], as: UTF8.self)
        return (oldMid, newMid)
    }

    static func carriesFileChanges(_ entries: [TranscriptEntry]) -> Bool {
        entries.contains { entry in
            if case let .activity(activity, _) = entry.content { return activity.diff != nil }
            return false
        }
    }

    static func lastTurnDiff(
        entries: [TranscriptEntry],
        harness: HarnessKind,
        isRunning: Bool,
        workspaceURL: URL
    ) -> CodexLastTurnDiff? {
        guard let start = entries.lastIndex(where: { entry in
            guard case let .user(text, _) = entry.content, entry.joinsRunningTurn != true else { return false }
            return harness != .claudeCode || ClaudeBashMessage.parse(text) == nil
        }) else { return nil }
        let text = entries[start...].flatMap { entry -> [String] in
            guard case let .activity(activity, .completed) = entry.content, activity.subtask == nil else { return [] }
            return activity.diffs.compactMap { diff in
                if harness == .claudeCode, hunkChange(for: diff) == nil, diff.oldText != nil { return nil }
                return unifiedDiff(for: diff, workspaceURL: workspaceURL)
            }
        }.joined()
        return CodexLastTurnDiff(turnID: entries[start].id.uuidString, text: text, isRunning: isRunning)
    }

    static func unifiedDiff(for diff: HarnessActivityDiff, workspaceURL: URL?) -> String? {
        let change: JSONValue
        if let hunks = hunkChange(for: diff) {
            change = hunks
        } else if let edits = diff.edits {
            let body = edits.flatMap { hunks(old: lines($0.oldText ?? ""), new: lines($0.newText ?? "")) }
            guard !body.isEmpty else { return nil }
            change = .object(["path": .string(diff.path), "kind": .object(["type": .string("update")]),
                              "diff": .string(body.joined(separator: "\n") + "\n")])
        } else {
            switch (diff.oldText, diff.newText) {
            case let (old?, new?):
                let body = hunks(old: lines(old), new: lines(new))
                guard !body.isEmpty else { return nil }
                change = .object(["path": .string(diff.path), "kind": .object(["type": .string("update")]),
                                  "diff": .string(body.joined(separator: "\n") + "\n")])
            case let (nil, new?):
                change = .object(["path": .string(diff.path), "kind": .object(["type": .string("add")]),
                                  "diff": .string(new)])
            case let (old?, nil):
                change = .object(["path": .string(diff.path), "kind": .object(["type": .string("delete")]),
                                  "diff": .string(old)])
            case (nil, nil):
                return nil
            }
        }
        return CodexFileChangeDiff.unifiedDiff(for: change, workspaceURL: workspaceURL)
    }

    static func hunks(old: [String], new: [String], context: Int = 3) -> [String] {
        var removed: Set<Int> = []
        var inserted: Set<Int> = []
        for change in new.difference(from: old) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var script: [(marker: Character, old: Int, new: Int, text: String)] = []
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < old.count || newIndex < new.count {
            if oldIndex < old.count, removed.contains(oldIndex) {
                script.append(("-", oldIndex, newIndex, old[oldIndex]))
                oldIndex += 1
            } else if newIndex < new.count, inserted.contains(newIndex) {
                script.append(("+", oldIndex, newIndex, new[newIndex]))
                newIndex += 1
            } else if oldIndex < old.count, newIndex < new.count {
                script.append((" ", oldIndex, newIndex, new[newIndex]))
                oldIndex += 1
                newIndex += 1
            } else {
                break
            }
        }
        var ranges: [ClosedRange<Int>] = []
        for index in script.indices where script[index].marker != " " {
            let range = max(0, index - context)...min(script.count - 1, index + context)
            if let last = ranges.last, range.lowerBound <= last.upperBound + 1 {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                ranges.append(range)
            }
        }
        var result: [String] = []
        for range in ranges {
            let slice = script[range]
            guard let first = slice.first else { continue }
            let oldCount = slice.count(where: { $0.marker != "+" })
            let newCount = slice.count(where: { $0.marker != "-" })
            let oldStart = oldCount == 0 ? first.old : first.old + 1
            let newStart = newCount == 0 ? first.new : first.new + 1
            result.append("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@")
            result += slice.map { "\($0.marker)\($0.text)" }
        }
        return result
    }

    private static func hunkChange(for diff: HarnessActivityDiff) -> JSONValue? {
        guard let unified = diff.unified, !unified.isEmpty else { return nil }
        let body: Substring
        if unified.hasPrefix("@@ ") {
            body = unified[...]
        } else if let range = unified.range(of: "\n@@ ") {
            body = unified[unified.index(after: range.lowerBound)...]
        } else {
            return nil
        }
        return .object(["path": .string(diff.path), "kind": .object(["type": .string("update")]),
                        "diff": .string(String(body))])
    }

    private static func whole(_ text: String) -> PermissionPreviewText {
        PermissionPreviewText(text: text, omittedLineCount: 0)
    }

    private static func kindName(_ kind: CodexFileChangeCardProjection.Kind) -> String {
        switch kind {
        case .add: "add"
        case .delete: "delete"
        case .update: "update"
        }
    }

    private static func lines(_ text: String) -> [String] {
        PermissionRequestPreviewProjection.lines(text)
    }
}

extension CodexFileChangeCardProjection.Row {
    func placed(in workspaceURL: URL?) -> Self {
        let target = change["kind"]?["move_path"]?.stringValue ?? id
        let displayPath = CodexFileChangeDiff.displayPath(target, workspaceURL: workspaceURL)
        return Self(
            id: id, change: change, displayPath: displayPath, fileName: URL(filePath: displayPath).lastPathComponent,
            kind: kind, state: state, lineCounts: lineCounts, preview: preview,
            fileURL: workspaceURL.flatMap { CodexFileChangeCardProjection.openableURL(for: target, workspaceURL: $0) },
            precomputedPreview: precomputedPreview,
            deferredTextDiff: deferredTextDiff
        )
    }
}
