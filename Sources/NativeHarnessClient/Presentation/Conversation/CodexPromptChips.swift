import Foundation

struct CodexPromptChipContent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case priorConversation, folder, pastedText, image, file, pullRequest, failingChecks, mergeConflict
        case annotations, comments, selections
    }

    var kind: Kind
    var title: String
    var detail: String?
    var help: String?
    var link: URL?
}

extension CodexPromptAttachments {
    func chips(imagePaths: [String]) -> [CodexPromptChipContent] {
        var chips: [CodexPromptChipContent] = []
        if referencesPriorConversation {
            chips.append(CodexPromptChipContent(kind: .priorConversation, title: L10n.string("Previous context")))
        }
        chips += shownFiles(imagePaths: imagePaths).map { file in
            CodexPromptChipContent(kind: Self.kind(of: file), title: file.name, detail: file.lineInfo, help: file.path,
                                   link: file.link)
        }
        chips += uploads.map { CodexPromptChipContent(kind: .file, title: $0) }
        if let number = mergeTaskPullRequest {
            chips.append(CodexPromptChipContent(kind: .pullRequest, title: L10n.format("PR #%@", String(number))))
        }
        if let first = failingChecks.first {
            let more = failingChecks.count - 1
            chips.append(CodexPromptChipContent(
                kind: .failingChecks, title: more == 0 ? first : L10n.format("%@ +%lld more", first, more)))
        }
        if let conflict = mergeConflict {
            chips.append(CodexPromptChipContent(kind: .mergeConflict, title: conflict.pullRequest.map {
                L10n.format("Merge conflicts - PR #%@", String($0))
            } ?? L10n.string("Merge conflicts")))
        }
        let annotationCount = annotations.count + responseAnnotationCount
        if annotationCount > 0 {
            chips.append(CodexPromptChipContent(
                kind: .annotations, title: BrowserComment.countTitle(annotationCount), help: Self.places(annotations)))
        }
        if !comments.isEmpty {
            chips.append(CodexPromptChipContent(
                kind: .comments, title: comments.count == 1 ? L10n.string("1 attached comment")
                    : L10n.format("%lld attached comments", comments.count), help: Self.places(comments)))
        }
        if !selections.isEmpty {
            chips.append(CodexPromptChipContent(
                kind: .selections, title: selections.count == 1 ? L10n.string("1 selection")
                    : L10n.format("%lld selections", selections.count),
                help: selections.map { "“\(Self.snippet($0))”" }.joined(separator: "\n")))
        }
        return chips
    }

    var modeTitles: [String] {
        modes.map { mode in
            switch mode {
            case .review: L10n.string("Review mode")
            case .pullRequestFix: L10n.string("PR fix")
            case .autoResolveConflicts: L10n.string("Auto resolve conflicts")
            }
        }
    }

    private static func kind(of file: File) -> CodexPromptChipContent.Kind {
        if file.path.hasSuffix("/") { return .folder }
        if file.isPasted { return .pastedText }
        return file.isImage ? .image : .file
    }

    private static func places(_ comments: [Comment]) -> String? {
        guard !comments.isEmpty else { return nil }
        return comments.map { comment in
            let place = [comment.path, comment.lines].compactMap { $0 }.joined(separator: ":")
            return place.isEmpty ? snippet(comment.body) : "\(place) — \(snippet(comment.body))"
        }.joined(separator: "\n")
    }

    private static func snippet(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > 160 ? String(flat.prefix(159)) + "…" : flat
    }
}
