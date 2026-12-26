import Foundation
import Markdown

struct TranscriptInlineContent: Equatable, Sendable, ExpressibleByStringLiteral {
    let attributed: AttributedString
    var plainText: String { String(attributed.characters) }

    init(plainText: String) {
        attributed = AttributedString(plainText)
    }

    init(stringLiteral value: String) {
        self = TranscriptNesting.read(value, plain: Self(plainText: value)) {
            Self(markup: Document(parsing: value, options: [.disableSmartOpts]))
        }
    }

    init(markup: any Markup, removingEmphasisMarks: Bool = false) {
        attributed = TranscriptAutolink.apply(to: Self.render([markup], removingEmphasisMarks: removingEmphasisMarks))
    }

    init(inlines: [any Markup], removingEmphasisMarks: Bool = false) {
        var rendered = Self.render(inlines, removingEmphasisMarks: removingEmphasisMarks)
        while let first = rendered.characters.first, first.isWhitespace {
            rendered.removeSubrange(rendered.startIndex..<rendered.characters.index(after: rendered.startIndex))
        }
        while let last = rendered.characters.last, last.isWhitespace {
            rendered.removeSubrange(rendered.characters.index(before: rendered.endIndex)..<rendered.endIndex)
        }
        attributed = TranscriptAutolink.apply(to: rendered)
    }

    init(line: String) {
        let (marked, isMarked) = TranscriptCJKEmphasis.prepare(line)
        let content = TranscriptNesting.read(marked, plain: Self(plainText: line)) {
            Self(markup: Document(parsing: marked, options: [.disableSmartOpts]), removingEmphasisMarks: isMarked)
        }
        self = content.attributed.characters.isEmpty ? Self(plainText: line) : content
    }

    func resolved(relativeTo workspace: URL?, found files: [String: URL] = [:]) -> AttributedString {
        guard let workspace else { return attributed }
        var result = attributed
        let directory = URL(filePath: workspace.path(percentEncoded: false), directoryHint: .isDirectory)
        for run in attributed.runs {
            if run.link == nil, run.inlinePresentationIntent?.contains(.code) == true {
                let code = String(attributed[run.range].characters)
                if let file = files[code] ?? TranscriptFileReference.url(for: code, in: directory) {
                    result[run.range].link = file
                }
                continue
            }
            if let file = run.link.flatMap({ Self.fileOnADrive($0) }) {
                result[run.range].link = file
                continue
            }
            guard let link = run.link, link.scheme == nil, !link.relativeString.hasPrefix("#") else { continue }
            let base = link.relativeString.hasPrefix("~/") ? FileManager.default.homeDirectoryForCurrentUser : directory
            let relative = link.relativeString.hasPrefix("~/") ? String(link.relativeString.dropFirst(2)) : link.relativeString
            guard let resolved = URL(string: relative, relativeTo: base)?.absoluteURL else { continue }
            result[run.range].link = resolved
        }
        return result
    }

    static func fileOnADrive(_ link: URL, rules: PathRules = .current) -> URL? {
        guard rules.isWindows, link.scheme?.count == 1 else { return nil }
        let parts = link.absoluteString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let path = parts[0].removingPercentEncoding, rules.isAbsolute(path) else { return nil }
        let file = URL(filePath: path)
        guard parts.count > 1, var components = URLComponents(url: file, resolvingAgainstBaseURL: false) else { return file }
        components.fragment = String(parts[1])
        return components.url ?? file
    }

    private static func render(_ markups: [any Markup], removingEmphasisMarks: Bool) -> AttributedString {
        var builder = InlineBuilder(removesMarks: removingEmphasisMarks)
        for markup in markups { builder.add(markup, style: InlineBuilder.Style(), depth: 0) }
        return builder.attributedString()
    }

    private struct InlineBuilder {
        struct Style: Equatable {
            var intent: InlinePresentationIntent = []
            var link: URL?? = nil
        }

        let removesMarks: Bool
        private var text = ""
        private var stretches: [(length: Int, style: Style)] = []

        mutating func add(_ markup: any Markup, style: Style, depth: Int) {
            guard depth < 64 else {
                append((markup as? any InlineMarkup)?.plainText ?? "", style)
                return
            }
            switch markup {
            case let text as Markdown.Text: return append(text.string, style)
            case let code as InlineCode:
                var codeStyle = style
                codeStyle.intent.formUnion(.code)
                return append(code.code, codeStyle)
            case is SoftBreak, is LineBreak: return append("\n", style)
            case let html as InlineHTML: return append(html.rawHTML, style)
            default: break
            }
            var inner = style
            switch markup {
            case is Emphasis: inner.intent.formUnion(.emphasized)
            case is Strong: inner.intent.formUnion(.stronglyEmphasized)
            case let strikethrough as Strikethrough:
                guard strikethrough.openingTildes != 1 else {
                    append("~", style)
                    for child in markup.children { add(child, style: style, depth: depth + 1) }
                    append("~", style)
                    return
                }
                inner.intent.formUnion(.strikethrough)
            default: break
            }
            if style.link == nil, let link = markup as? Link, let destination = link.destination {
                inner.link = .some(Self.url(removesMarks ? TranscriptCJKEmphasis.removingMarks(destination) : destination))
            }
            for child in markup.children { add(child, style: inner, depth: depth + 1) }
        }

        init(removesMarks: Bool) {
            self.removesMarks = removesMarks
        }

        private mutating func append(_ piece: String, _ style: Style) {
            let piece = removesMarks ? TranscriptCJKEmphasis.removingMarks(piece) : piece
            let length = piece.unicodeScalars.count
            guard length > 0 else { return }
            text += piece
            if let last = stretches.last, last.style == style {
                stretches[stretches.count - 1].length += length
            } else {
                stretches.append((length, style))
            }
        }

        func attributedString() -> AttributedString {
            var result = AttributedString(text)
            var start = result.startIndex
            for stretch in stretches {
                let end = result.unicodeScalars.index(start, offsetBy: stretch.length)
                if !stretch.style.intent.isEmpty { result[start..<end].inlinePresentationIntent = stretch.style.intent }
                if case let .some(link) = stretch.style.link { result[start..<end].link = link }
                start = end
            }
            return result
        }

        private static func url(_ destination: String) -> URL? {
            let escaped = destination.replacingOccurrences(of: "%(?![0-9A-Fa-f]{2})", with: "%25", options: .regularExpression)
            return escaped.addingPercentEncoding(withAllowedCharacters: linkCharacters).flatMap { URL(string: $0) }
        }

        private static let linkCharacters = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
    }
}

private extension Strikethrough {
    var openingTildes: Int? {
        guard let start = range?.lowerBound, let first = child(at: 0)?.range?.lowerBound, first.line == start.line
        else { return nil }
        return first.column - start.column
    }
}

enum TranscriptFileReference {
    nonisolated(unsafe) private static let pathAndLine =
        /^(.+?)(?::([0-9]+)(?::([0-9]+))?|#L([0-9]+)(?:C([0-9]+))?(?:-L?[0-9]+)?)?$/
    static func path(in code: String) -> (path: String, line: Substring?, column: Substring?)? {
        let text = code.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 1_024, !text.contains("\n"), !text.contains("://"),
              let match = text.wholeMatch(of: pathAndLine)
        else { return nil }
        let path = String(match.1)
        guard path.contains("/") || path.contains(".") || PathRules.current.isWindows && path.contains("\\") else { return nil }
        return (path, match.2 ?? match.4, match.3 ?? match.5)
    }

    static func waiting(in text: AttributedString, workspace: URL) -> [String] {
        text.runs.compactMap { run in
            guard run.link == nil, run.inlinePresentationIntent?.contains(.code) == true else { return nil }
            let code = String(text[run.range].characters)
            guard let (path, _, _) = path(in: code), WorkspaceFileLocation.mayLook(at: path, from: workspace),
                  !WorkspaceFileLocation.canLookQuickly(at: path, from: workspace) else { return nil }
            return code
        }
    }

    static func url(for code: String, in workspace: URL, waiting: Bool = false) -> URL? {
        guard let (path, line, column) = path(in: code),
              waiting ? WorkspaceFileLocation.mayLook(at: path, from: workspace)
                  : WorkspaceFileLocation.canLookQuickly(at: path, from: workspace) else { return nil }
        let file = path.hasPrefix("~/")
            ? FileManager.default.homeDirectoryForCurrentUser.appending(path: String(path.dropFirst(2)))
            : WorkspaceFileLocation.url(for: path, in: workspace)
        let standardized = file.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path(percentEncoded: false), isDirectory: &isDirectory)
        else { return nil }
        if isDirectory.boolValue {
            return path.count > 1 && line == nil ? standardized : nil
        }
        guard let line else { return standardized }
        var components = URLComponents(url: standardized, resolvingAgainstBaseURL: false)
        components?.fragment = "L\(line)" + (column.map { "C\($0)" } ?? "")
        return components?.url ?? standardized
    }
}
