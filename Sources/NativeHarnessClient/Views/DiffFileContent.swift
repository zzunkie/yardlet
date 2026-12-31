import AppKit
import SwiftUI

struct DiffMarkdownPreview {
    var isOn: Binding<Bool>
    let loadID: String
    let documentFolder: URL?
    let load: @MainActor () async -> MarkdownReviewDiff.Outcome
}

struct DiffFileContent: View {
    nonisolated static let lineTintOpacity = 0.075
    nonisolated static let selectionOpacity = 0.14
    let file: DiffFile
    let width: CGFloat
    let showsHeader: Bool
    let commentRoot: String?
    @Binding var comments: [DiffComment]

    let markdownPreview: DiffMarkdownPreview?
    let fileTasks: FileTasks
    let fileURL: URL?

    @State private var newComment: DiffLineSelection?
    @FocusState private var linesFocused: Bool
    @Environment(\.openURL) private var openURL
    @State private var selection: DiffLineSelection?
    @State private var hoveredLineID: Int?
    @State private var markdownOutcome: MarkdownReviewDiff.Outcome?
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletCodeFont) private var codeFont
    @Environment(\.diffCommentEdits) private var commentEdits

    init(file: DiffFile, width: CGFloat, showsHeader: Bool, commentRoot: String?,
         comments: Binding<[DiffComment]>, newComment: DiffLineSelection? = nil,
         markdownPreview: DiffMarkdownPreview? = nil, fileTasks: FileTasks = FileTasks(), fileURL: URL? = nil) {
        self.file = file
        self.fileURL = fileURL
        self.width = width
        self.showsHeader = showsHeader
        self.commentRoot = commentRoot
        self.markdownPreview = markdownPreview
        self.fileTasks = fileTasks
        _comments = comments
        _newComment = State(initialValue: newComment)
        _selection = State(initialValue: newComment)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                HStack(alignment: .top, spacing: ParitySpace.s8) {
                    VStack(alignment: .leading, spacing: ParitySpace.s4) {
                        Text(file.path).font(.callout.weight(.semibold)).textSelection(.enabled)
                            .lineLimit(2).truncationMode(.middle).help(file.path)
                        Self.summary(file)
                        if !fileTasks.isEmpty { FileTasksLine(tasks: fileTasks) }
                    }
                    Spacer(minLength: 0)
                    if let markdownPreview { MarkdownReviewToggle(isOn: markdownPreview.isOn) }
                }.padding(ParitySpace.s12)
                Divider()
            }
            if let markdownPreview, markdownPreview.isOn.wrappedValue {
                switch markdownOutcome {
                case nil:
                    ProgressView(L10n.string("Loading preview…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case let .rows(rows)?:
                    MarkdownReviewView(rows: rows, documentFolder: markdownPreview.documentFolder)
                case let .unavailable(message)?:
                    Label(message, systemImage: "doc.richtext")
                        .font(.caption).foregroundStyle(.secondaryText)
                        .padding(ParitySpace.s8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(ParityTheme.subtleFill)
                    lines
                }
            } else {
                lines
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: markdownPreview.flatMap { $0.isOn.wrappedValue ? $0.loadID : nil }) {
            guard let markdownPreview, markdownPreview.isOn.wrappedValue else { return }
            markdownOutcome = nil
            let outcome = await markdownPreview.load()
            guard !Task.isCancelled else { return }
            markdownOutcome = outcome
        }
    }

    @ViewBuilder
    private var lines: some View {
        let maxLine = file.lines.reduce(0) { max($0, $1.oldLine ?? 0, $1.newLine ?? 0) }
        let gutterWidth = max(38, CGFloat(String(maxLine).count) * codeFont.size(7, scale: interfaceScale) + 14)
        let shown = shownComments
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(L10n.string("Old")).frame(width: gutterWidth)
                Text(L10n.string("New")).frame(width: gutterWidth)
                Text(L10n.string("Changes")).padding(.leading, 10)
            }.font(.caption).foregroundStyle(.secondaryText).padding(.vertical, 5)
            Divider()
            GeometryReader { viewport in
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(file.shownLines) { line in
                            row(line, gutterWidth: gutterWidth)
                            ForEach(shown[line.id] ?? []) { comment in
                                commentCard(savedCard(comment), gutterWidth: gutterWidth, viewport: viewport.size.width)
                            }
                            if let newComment, endLineID(of: newComment) == line.id {
                                commentCard(newCard(newComment), gutterWidth: gutterWidth, viewport: viewport.size.width)
                            }
                        }
                    }
                    .frame(minWidth: width, minHeight: viewport.size.height, alignment: .topLeading)
                }
                .defaultScrollAnchor(.topLeading)
                .defaultScrollAnchor(.topLeading, for: .alignment)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($linesFocused)
        .onCopyCommand {
            guard linesFocused, let selection else { return [] }
            return [NSItemProvider(object: file.code(from: selection.anchor, to: selection.extent) as NSString)]
        }
    }

    private func row(_ line: DiffLine, gutterWidth: CGFloat) -> some View {
        let commentable = commentRoot != nil && line.commentAnchor != nil
        let isSelected = isInSelection(line)
        return HStack(spacing: 0) {
            HStack(spacing: 0) {
                lineNumber(line.oldLine, width: gutterWidth)
                lineNumber(line.newLine, width: gutterWidth)
            }
            .overlay(alignment: .leading) {
                if commentable, hoveredLineID == line.id {
                    Button { startComment(at: line) } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 9 * interfaceScale, weight: .bold))
                            .foregroundStyle(ParityTheme.onAccent)
                            .frame(width: 16 * interfaceScale, height: 16 * interfaceScale)
                            .background(ParityTheme.accent, in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .parityPointer()
                    .padding(.leading, 3)
                    .help(L10n.string("Request changes"))
                    .accessibilityLabel(L10n.string("Request changes"))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard line.commentAnchor != nil else { return }
                choose(line, extending: NSEvent.modifierFlags.contains(.shift))
                linesFocused = true
            }
            Text(line.text.isEmpty ? " " : line.text)
                .font(codeFont.font(ofSize: codeFont.size(12, scale: interfaceScale), weight: Self.weight(for: line.kind))).fontDesign(nil)
                .textSelection(.enabled).foregroundStyle(Self.foreground(for: line.kind))
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10).padding(.vertical, 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.background(for: line.kind))
        .background(isSelected ? ParityTheme.accent.opacity(Self.selectionOpacity) : .clear)
        .onHover { hovering in
            if hovering { hoveredLineID = line.id } else if hoveredLineID == line.id { hoveredLineID = nil }
        }
        .contextMenu { lineMenu(line, commentable: commentable) }
    }

    @ViewBuilder
    private func lineMenu(_ line: DiffLine, commentable: Bool) -> some View {
        let chosen = selection.flatMap { isInSelection(line) && $0.anchor != $0.extent ? $0 : nil }
        if let chosen {
            Button(L10n.string("Copy selected lines")) {
                TranscriptClipboard.copy(file.code(from: chosen.anchor, to: chosen.extent))
            }
        } else if line.commentAnchor != nil {
            Button(L10n.string("Copy line")) { TranscriptClipboard.copy(file.code(from: line.id, to: line.id)) }
        }
        if let hunk = file.hunk(containing: line.id) {
            Button(L10n.string("Copy hunk")) { TranscriptClipboard.copy(hunk) }
        }
        Divider()
        Button(L10n.string("Copy path")) { TranscriptClipboard.copy(file.path) }
        if let number = line.newLine ?? line.oldLine {
            Button(L10n.string("Copy path and line")) { TranscriptClipboard.copy("\(file.path):\(number)") }
        }
        if let fileURL {
            Divider()
            Button(L10n.string("Open in Files")) { openURL(DiffFile.url(fileURL, line: line.newLine)) }
            Button(L10n.string("Show in Finder")) { FileMenuActions.reveal(fileURL) }
        }
        if commentable {
            Divider()
            Button(L10n.string("Request changes")) { startComment(at: line) }
        }
    }

    private func lineNumber(_ number: Int?, width: CGFloat) -> some View {
        Text(number.map(String.init) ?? "")
            .font(codeFont.font(ofSize: codeFont.size(11, scale: interfaceScale))).fontDesign(nil)
            .foregroundStyle(.secondaryText)
            .frame(width: width - 6, alignment: .trailing).padding(.trailing, 6)
            .padding(.vertical, 3)
            .background(ParityTheme.subtleFill)
    }

    private var shownComments: [Int: [DiffComment]] {
        commentRoot.map { file.lineIDs(showing: comments, under: $0) } ?? [:]
    }

    private func commentCard(_ card: DiffCommentCard, gutterWidth: CGFloat, viewport: CGFloat) -> some View {
        card
            .frame(width: max(240, min(640, viewport - gutterWidth * 2 - 24)), alignment: .leading)
            .padding(.leading, gutterWidth * 2 + 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func savedCard(_ comment: DiffComment) -> DiffCommentCard {
        DiffCommentCard(
            title: comment.lineTitle, text: comment.body, edit: commentEdits.read(comment.id), isNew: false,
            onSave: { body in
                guard let index = comments.firstIndex(where: { $0.id == comment.id }) else { return }
                comments[index].body = body
            },
            onDelete: { comments.removeAll { $0.id == comment.id } },
            onEdit: { commentEdits.keep($0, comment.id) }
        )
    }

    private func newCard(_ lines: DiffLineSelection) -> DiffCommentCard {
        let title = file.comment(from: lines.anchor, to: lines.extent, workspaceRoot: commentRoot, body: "")?.lineTitle ?? ""
        return DiffCommentCard(
            title: title, isNew: true,
            onSave: { body in
                if let comment = file.comment(from: lines.anchor, to: lines.extent, workspaceRoot: commentRoot, body: body) {
                    comments.append(comment)
                }
                newComment = nil
                selection = nil
            },
            onCancel: {
                newComment = nil
                selection = nil
            }
        )
    }

    private func startComment(at line: DiffLine) {
        let lines = selection.flatMap { isInSelection(line) ? $0 : nil } ?? DiffLineSelection(line: line.id)
        newComment = lines
        selection = lines
    }

    private func choose(_ line: DiffLine, extending: Bool) {
        guard newComment == nil else { return }
        selection = DiffLineSelection.choosing(line.id, extending: extending, from: selection)
    }

    private func isInSelection(_ line: DiffLine) -> Bool {
        selection?.ids.contains(line.id) == true
    }

    private func endLineID(of lines: DiffLineSelection) -> Int {
        lines.ids.upperBound
    }

    static func summary(_ file: DiffFile) -> some View {
        HStack(spacing: 5) {
            Text(file.headStatus).foregroundStyle(.secondaryText)
            Text("+\(file.additionCount)").foregroundStyle(NewDesign.isOn ? ParityTheme.statusSuccess : .green)
            Text("−\(file.deletionCount)").foregroundStyle(NewDesign.isOn ? ParityTheme.statusBad : .red)
        }
        .font(.caption.monospacedDigit()).fixedSize()
        .accessibilityElement(children: .combine)
    }

    private static func weight(for kind: DiffLineKind) -> NSFont.Weight {
        switch kind {
        case .fileHeader, .hunkHeader: .semibold
        default: .regular
        }
    }

    private static func foreground(for kind: DiffLineKind) -> Color {
        if NewDesign.isOn { return kind == .hunkHeader || kind == .metadata ? ParityTheme.text2 : ParityTheme.text }
        return switch kind {
        case .addition: .green
        case .deletion: .red
        case .hunkHeader: .blue
        case .fileHeader: .primary
        case .context, .metadata: ParityTheme.text2
        }
    }

    private static func background(for kind: DiffLineKind) -> Color {
        if NewDesign.isOn {
            switch kind {
            case .addition: return ParityTheme.addFill
            case .deletion: return ParityTheme.delFill
            case .hunkHeader, .fileHeader: return ParityTheme.well
            default: return .clear
            }
        }
        return switch kind {
        case .addition: .green.opacity(Self.lineTintOpacity)
        case .deletion: .red.opacity(Self.lineTintOpacity)
        case .hunkHeader: .blue.opacity(0.055)
        case .fileHeader: ParityTheme.subtleFill
        default: .clear
        }
    }
}
