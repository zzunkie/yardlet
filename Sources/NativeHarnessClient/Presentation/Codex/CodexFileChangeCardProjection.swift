import Foundation

enum CodexFileChangeCardProjection {
    static let fileByteLimit = 1_048_576
    static let cardByteLimit = 4 * 1_048_576
    static let previewLineLimit = 1_000
    static let lineCharacterLimit = 1_000

    enum Kind: Equatable, Sendable {
        case add, delete, update
    }

    enum State: Equatable, Sendable {
        case inProgress
        case stopped
        case applied
        case rejected
    }

    enum PreviewAvailability: Equatable, Sendable {
        case available
        case tooLarge
        case missing
    }

    struct LineCounts: Equatable, Sendable {
        let additions: Int
        let deletions: Int
    }

    struct Row: Equatable, Identifiable, Sendable {
        let id: String
        let change: JSONValue
        let displayPath: String
        let fileName: String
        let kind: Kind
        let state: State
        let lineCounts: LineCounts?
        let preview: PreviewAvailability
        let fileURL: URL?
        var precomputedPreview: Preview? = nil
        var deferredTextDiff: HarnessActivityDiff? = nil

        var canExpand: Bool { preview != .missing }

        func location(_ handoff: CodexChangeHandoff? = nil) -> URL? {
            guard let url = fileURL ?? handoff?.verifiedURL else { return nil }
            let line = handoff?.line.map(Int.init) ?? (preview == .available ? previewLines.firstChangedLine : nil)
            guard let line, var place = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
            place.fragment = "L\(line)" + (handoff?.column.map { "C\($0)" } ?? "")
            return place.url ?? url
        }

        var previewLines: Preview {
            if let precomputedPreview { return precomputedPreview }
            if let deferredTextDiff { return ConversationFileChangeProjection.preview(for: deferredTextDiff) }
            return CodexFileChangeCardProjection.preview(for: change)
        }

        var verb: String {
            switch (state, kind) {
            case (.inProgress, .add): L10n.string("Creating")
            case (.inProgress, .delete): L10n.string("Deleting")
            case (.inProgress, .update): L10n.string("Editing")
            case (.stopped, .add): L10n.string("Stopped creating")
            case (.stopped, .delete): L10n.string("Stopped deleting")
            case (.stopped, .update): L10n.string("Stopped editing")
            case (.applied, .add): L10n.string("Created")
            case (.applied, .delete): L10n.string("Deleted")
            case (.applied, .update): L10n.string("Edited")
            case (.rejected, _): L10n.string("Rejected")
            }
        }

        var expandedTitle: String? {
            guard state == .applied, preview == .available else { return nil }
            switch kind {
            case .add: return L10n.string("Created file")
            case .delete: return L10n.string("Deleted file")
            case .update: return L10n.string("Edited file")
            }
        }

        var accessibilityValue: String {
            guard let lineCounts else { return verb }
            return "\(verb), +\(lineCounts.additions) −\(lineCounts.deletions)"
        }
    }

    struct Preview: Equatable, Sendable {
        struct Line: Equatable, Identifiable, Sendable {
            enum Kind: Equatable, Sendable {
                case addition, deletion, context
                case separator
            }

            let id: Int
            let kind: Kind
            let number: Int?
            let text: String
        }

        let lines: [Line]
        let hiddenLineCount: Int
        let firstChangedLine: Int?

        static let empty = Preview(lines: [], hiddenLineCount: 0, firstChangedLine: nil)
    }

    static func rows(for item: CodexFileChangeItem, isTurnFinished: Bool, workspaceURL: URL?) -> [Row] {
        var paths: [String] = []
        var latest: [String: JSONValue] = [:]
        for change in item.changes {
            guard let path = change["path"]?.stringValue, !path.isEmpty else { continue }
            if latest[path] == nil { paths.append(path) }
            latest[path] = change
        }
        let state = state(for: item.status, isTurnFinished: isTurnFinished)
        var budget = cardByteLimit
        return paths.compactMap { path in
            guard let change = latest[path] else { return nil }
            let preview: PreviewAvailability
            if let size = change["diff"]?.stringValue?.utf8.count {
                if size > fileByteLimit || size > budget {
                    preview = .tooLarge
                } else {
                    budget -= size
                    preview = .available
                }
            } else {
                preview = .missing
            }
            let counts = preview == .available ? CodexFileChangeDiff.lineCounts(for: change) : nil
            let target = change["kind"]?["move_path"]?.stringValue ?? path
            let displayPath = CodexFileChangeDiff.displayPath(target, workspaceURL: workspaceURL)
            return Row(
                id: path,
                change: change,
                displayPath: displayPath,
                fileName: URL(filePath: displayPath).lastPathComponent,
                kind: kind(of: change),
                state: state,
                lineCounts: counts.flatMap { counts in
                    counts.additions == 0 && counts.deletions == 0
                        ? nil : LineCounts(additions: counts.additions, deletions: counts.deletions)
                },
                preview: preview,
                fileURL: workspaceURL.flatMap { openableURL(for: target, workspaceURL: $0) }
            )
        }
    }

    static func state(for status: String, isTurnFinished: Bool) -> State {
        switch status.lowercased() {
        case "inprogress", "in_progress": isTurnFinished ? .stopped : .inProgress
        case "completed": .applied
        default: .rejected
        }
    }

    static func preview(for change: JSONValue, lineLimit: Int = previewLineLimit) -> Preview {
        guard let text = CodexFileChangeDiff.unifiedDiff(for: change, workspaceURL: nil) else { return .empty }
        var lines: [Preview.Line] = []
        var hidden = 0
        var firstAddition: Int?
        var firstDeletion: Int?
        var sawHunk = false
        for line in UnifiedDiffParser().parse(text).lines {
            let kind: Preview.Line.Kind
            let number: Int?
            switch line.kind {
            case .hunkHeader:
                let isFirstHunk = !sawHunk
                sawHunk = true
                if isFirstHunk { continue }
                kind = .separator
                number = nil
            case .addition:
                kind = .addition
                number = line.newLine
                firstAddition = firstAddition ?? line.newLine
            case .deletion:
                kind = .deletion
                number = line.oldLine
                firstDeletion = firstDeletion ?? line.oldLine
            case .context:
                kind = .context
                number = line.newLine
            case .fileHeader, .metadata:
                continue
            }
            guard lines.count < lineLimit else {
                hidden += 1
                continue
            }
            let body = kind == .separator ? "" : String(line.text.dropFirst())
            lines.append(Preview.Line(
                id: lines.count,
                kind: kind,
                number: number,
                text: body.count > lineCharacterLimit ? String(body.prefix(lineCharacterLimit)) + "…" : body
            ))
        }
        return Preview(lines: lines, hiddenLineCount: hidden, firstChangedLine: firstAddition ?? firstDeletion)
    }

    static func fileURL(for path: String, workspaceURL: URL) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !PathRules.current.names(trimmed).contains("..") else { return nil }
        let root = workspaceURL.standardizedFileURL
        let candidate = PathRules.current.url(for: trimmed, in: root).standardizedFileURL
        return PathRules.current.isStrictlyInside(candidate, folder: root) ? candidate : nil
    }

    static func openableURL(for path: String, workspaceURL: URL) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return fileURL(for: trimmed, workspaceURL: workspaceURL)
            ?? (PathRules.current.isAbsolute(trimmed) ? URL(filePath: trimmed).standardizedFileURL : nil)
    }

    private static func kind(of change: JSONValue) -> Kind {
        switch change["kind"]?["type"]?.stringValue ?? change["kind"]?.stringValue {
        case "add": .add
        case "delete": .delete
        default: .update
        }
    }
}
