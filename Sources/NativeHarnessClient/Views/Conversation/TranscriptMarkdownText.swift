import SwiftUI

struct TranscriptMarkdownText: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.pauseTranscriptFollowing) private var pauseFollowing
    @Environment(\.conversationFindSlot) private var findSlot
    let text: String
    let initialCharacterLimit: Int
    let dialect: TranscriptMarkdownDialect
    @State private var showsAll = false

    init(text: String, characterLimit: Int = TranscriptRenderWindow.chunkCharacterLimit,
         dialect: TranscriptMarkdownDialect = .standard) {
        self.text = text
        initialCharacterLimit = characterLimit
        self.dialect = dialect
    }

    var body: some View {
        let window = TranscriptRenderWindow(text: text, characterLimit: initialCharacterLimit, showsAll: showsAll)
        VStack(alignment: .leading, spacing: 8) {
            renderedText(window.text)
                .environment(\.transcriptMarkdownPreview, window.hasMore ? window.text : nil)
            if window.isWindowed {
                Button(
                    window.hasMore
                        ? L10n.string("Show more")
                        : L10n.string("Show less")
                ) {
                    pauseFollowing()
                    showsAll.toggle()
                }
                .parityLinkButton()
                .parityPointer()
                .font(.yardlet(.caption2, scale: interfaceScale))
            }
        }
        .onChange(of: findSlot?.active, initial: true) { _, active in revealFindMatch(active, in: window) }
    }

    @ViewBuilder
    private func renderedText(_ visibleText: String) -> some View {
        TranscriptMarkdownDocumentView(source: visibleText, fullSource: text, dialect: dialect)
    }

    private func revealFindMatch(_ active: ConversationFindLocation?, in window: TranscriptRenderWindow) {
        guard window.hasMore, let active, let query = findSlot?.query else { return }
        let shown = ConversationFindEngine.markdownSegments(window.text, dialect: dialect).first { $0.key == active.key }
        if let shown, ConversationFindEngine.occurrences(of: query, in: shown.text).count > active.occurrence { return }
        showsAll = true
    }
}

private struct TranscriptMarkdownDocumentView: View {
    let source: String
    let fullSource: String
    let dialect: TranscriptMarkdownDialect
    @State private var last = LastReading()

    var body: some View {
        TranscriptMarkdownBlocksView(blocks: last.blocks(source, dialect: dialect), fullSource: fullSource,
                                     dialect: dialect, path: [])
    }

    private final class LastReading {
        private var source: String?
        private var dialect = TranscriptMarkdownDialect.standard
        private var blocks: [TranscriptMarkdownBlock] = []

        func blocks(_ source: String, dialect: TranscriptMarkdownDialect) -> [TranscriptMarkdownBlock] {
            if source == self.source, dialect == self.dialect { return blocks }
            blocks = TranscriptMarkdownDocument(source, dialect: dialect, readings: .shared).blocks
            self.source = source
            self.dialect = dialect
            return blocks
        }
    }
}

private struct TranscriptMarkdownBlocksView: View {
    let blocks: [TranscriptMarkdownBlock]
    let fullSource: String
    let dialect: TranscriptMarkdownDialect
    let path: [Int]

    private enum Run {
        case prose([TranscriptProseBlock])
        case block(TranscriptMarkdownBlock, index: Int)
    }

    private var runs: [Run] {
        var runs: [Run] = []
        var prose: [TranscriptProseBlock] = []
        for (index, block) in blocks.enumerated() {
            if block.isProse {
                prose.append(TranscriptProseBlock(block: block, path: path + [index]))
                continue
            }
            if !prose.isEmpty { runs.append(.prose(prose)) }
            prose = []
            runs.append(.block(block, index: index))
        }
        if !prose.isEmpty { runs.append(.prose(prose)) }
        return runs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ParityTheme.proseBlockSpacing) {
            ForEach(Array(runs.enumerated()), id: \.offset) { _, run in
                switch run {
                case let .prose(blocks):
                    TranscriptProseRun(blocks: blocks, fullSource: fullSource, dialect: dialect)
                case let .block(block, index):
                    TranscriptMarkdownBlockView(block: block, fullSource: fullSource, dialect: dialect, path: path + [index])
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TranscriptProseRun: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletColorTheme) private var theme
    @Environment(\.yardletCodeFont) private var codeFont
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.transcriptWorkspaceURL) private var workspaceURL
    @Environment(\.conversationFindSlot) private var findSlot
    @Environment(\.conversationFind) private var conversationFind
    @Environment(\.transcriptCopyDetails) private var copyDetails
    let blocks: [TranscriptProseBlock]
    let fullSource: String
    let dialect: TranscriptMarkdownDialect

    var body: some View {
        let active = findSlot?.active
        TranscriptProseText(
            blocks: blocks, fullSource: fullSource, dialect: dialect,
            style: TranscriptProseStyle(scale: interfaceScale, isDark: colorScheme == .dark, workspaceURL: workspaceURL,
                                        codeFont: codeFont, uiFont: theme.font, text: theme[ThemeMode(colorScheme)].text),
            find: TranscriptProseFind(query: findSlot?.query, active: active,
                                      scrollToken: active == nil ? nil : conversationFind?.scrollRequest?.token,
                                      model: conversationFind),
            copyDetails: copyDetails
        )
    }
}

struct TranscriptPlainText: View {
    @Environment(\.yardletColorTheme) private var theme
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.conversationFindSlot) private var findSlot
    @Environment(\.conversationFind) private var conversationFind
    let text: String

    var body: some View {
        let active = findSlot?.active
        TranscriptProseText(
            blocks: [TranscriptProseBlock(block: .paragraph(TranscriptInlineContent(plainText: text)), path: [])],
            fullSource: text, dialect: .standard,
            style: TranscriptProseStyle(scale: interfaceScale, isDark: colorScheme == .dark,
                                       uiFont: theme.font, text: theme[ThemeMode(colorScheme)].text),
            find: TranscriptProseFind(query: findSlot?.query, active: active,
                                      scrollToken: active == nil ? nil : conversationFind?.scrollRequest?.token,
                                      model: conversationFind),
            segmentKey: .text, fitsWidth: true
        )
    }
}

private struct TranscriptCopyDetailsKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    @Entry var transcriptMarkdownPreview: String?

    var transcriptCopyDetails: String? {
        get { self[TranscriptCopyDetailsKey.self] }
        set { self[TranscriptCopyDetailsKey.self] = newValue }
    }
}

struct TranscriptMarkdownBlockView: View {
    @Environment(\.workspaceMarkdownDocument) private var fileMarkdown
    @Environment(\.transcriptMarkdownPreview) private var preview
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.transcriptItemID) private var itemID
    let block: TranscriptMarkdownBlock
    let fullSource: String
    let dialect: TranscriptMarkdownDialect
    let path: [Int]
    var listItemOffset = 0
    var listItemCount: Int? = nil

    var body: some View {
        switch block {
        case let .paragraph(text):
            TranscriptInlineMarkdownText(
                text: text, font: ParityTheme.conversationFont(scale: interfaceScale), findKey: .block(path)
            ).equatable()

        case let .heading(level, text):
            TranscriptInlineMarkdownText(text: text, font: headingFont(level), findKey: .block(path))
                .padding(.top, level <= 2 ? 3 : 0)

        case let .unorderedList(items, isLoose):
            list(items, start: nil, isLoose: isLoose)

        case let .orderedList(start, items, isLoose):
            list(items, start: start, isLoose: isLoose)

        case let .blockQuote(blocks):
            children(blocks, path: path)
                .padding(.leading, 13)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(ParityTheme.strongSeparator)
                        .frame(width: 3)
                }
                .foregroundStyle(.secondary)

        case let .code(language, text):
            TranscriptCodeBlock(language: language, text: text, findKey: .block(path)) {
                TranscriptCopyPayload.code(in: completeBlock())
            }

        case let .mermaid(text):
            TranscriptMermaidBlock(text: text, findKey: .block(path)) {
                TranscriptCopyPayload.code(in: completeBlock())
            }

        case let .table(headers, rows, alignments):
            TranscriptMarkdownTable(headers: headers, rows: rows, alignments: alignments, path: path, copy: copyTable)

        case .divider:
            Divider()

        case let .pictures(pictures):
            TranscriptMarkdownPictures(pictures: pictures, fullSource: fullSource, dialect: dialect)

        case let .suggestedTask(task):
            CodexSuggestedTaskCard(task: task)

        case let .details(summary, isOpen, blocks):
            CodexDetailsBlock(summary: summary, startsOpen: isOpen, path: path) {
                children(blocks, path: path)
            }

        case let .reviewComments(comments):
            CodexReviewCommentsCard(comments: comments)

        case let .visualization(visualization):
            CodexVisualizationView(visualization: visualization,
                                   key: "codex-visualization:\(itemID ?? String(fullSource.hashValue)):\(path):\(visualization.file)")
        }
    }

    private func completeBlock() -> TranscriptMarkdownBlock? {
        guard let preview, fileMarkdown == nil else { return block }
        return TranscriptMarkdownDocument.completeBlock(at: path, preview: preview, source: fullSource, dialect: dialect)
    }

    private func copyTable() {
        guard case let .table(headers, rows, alignments) = completeBlock() else { return }
        TranscriptTableCopy.copy(headers: headers, rows: rows, alignments: alignments)
    }

    private func list(_ items: [TranscriptMarkdownListItem], start: Int?, isLoose: Bool) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: (isLoose ? 15 : 10) * interfaceScale) {
            ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                GridRow(alignment: .top) {
                    Group {
                        if let checked = item.checked {
                            Image(systemName: checked ? "checkmark.square" : "square")
                        } else if let start, let count = listItemCount {
                            Text(verbatim: "\(start - listItemOffset + count - 1).").hidden()
                                .overlay(alignment: .trailing) { Text(verbatim: "\(start + offset).") }
                        } else {
                            Text(start.map { "\($0 + offset)." } ?? "•")
                        }
                    }
                    .font(ParityTheme.conversationFont(scale: interfaceScale))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .gridColumnAlignment(.trailing)
                    children(item.blocks, path: path + [listItemOffset + offset])
                }
            }
        }
    }

    private func children(_ blocks: [TranscriptMarkdownBlock], path: [Int]) -> AnyView {
        AnyView(TranscriptMarkdownBlocksView(blocks: blocks, fullSource: fullSource, dialect: dialect, path: path))
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .yardlet(.title2, scale: interfaceScale).weight(.semibold)
        case 2: .yardlet(.title3, scale: interfaceScale).weight(.semibold)
        case 3: .yardlet(.headline, scale: interfaceScale)
        default: .yardlet(.body, scale: interfaceScale).weight(.semibold)
        }
    }
}

struct TranscriptInlineMarkdownText: View, Equatable {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.font == rhs.font && lhs.findKey == rhs.findKey
            && lhs.placesFindAnchor == rhs.placesFindAnchor && lhs.lineSpacing == rhs.lineSpacing
    }
    @Environment(\.transcriptWorkspaceURL) private var workspaceURL
    @Environment(\.conversationFindSlot) private var findSlot
    @Environment(\.colorScheme) private var colorScheme
    let text: TranscriptInlineContent
    let font: Font
    var findKey: ConversationFindSegmentKey? = nil
    var placesFindAnchor = true
    var lineSpacing = ParityTheme.proseLineSpacing

    var body: some View {
        var attributed = text.resolved(relativeTo: workspaceURL)
        let fraction = findKey.flatMap { key in
            findSlot.flatMap { slot in
                ConversationFindStyle.mark(&attributed, query: slot.query, active: slot.active,
                                           key: key, scheme: colorScheme)
            }
        }
        return Text(attributed)
            .font(font)
            .lineSpacing(lineSpacing * interfaceScale)
            .tint(ParityTheme.accentText)
            .fixedSize(horizontal: false, vertical: true)
            .conversationFindAnchor(placesFindAnchor ? fraction : nil)
    }
}

private struct TranscriptMarkdownTable: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.conversationFindSlot) private var findSlot
    @Environment(\.pauseTranscriptFollowing) private var pauseFollowing
    @Environment(\.revealsSentMessageActions) private var revealsActions
    let headers: [TranscriptInlineContent]
    let rows: [[TranscriptInlineContent]]
    let alignments: [TranscriptTableAlignment]
    var path: [Int] = []
    var isExpanded = false
    let copy: () -> Void
    @State private var isHovering = false
    @State private var showsExpanded = false
    @State private var focusBookmark: WindowFocusBookmark?
    @State private var measuredWords = MeasuredWords()

    private final class MeasuredWords {
        private var headers: [TranscriptInlineContent] = []
        private var rows: [[TranscriptInlineContent]] = []
        private var scale: CGFloat = 0
        private var values: [[CGFloat]] = []

        func words(headers: [TranscriptInlineContent], rows: [[TranscriptInlineContent]],
                   scale: CGFloat) -> [[CGFloat]] {
            if self.scale == scale, self.headers == headers, self.rows == rows, !values.isEmpty {
                return values
            }
            let columnCount = headers.count
            let computed = ([headers] + rows).enumerated().map { row, cells in
                (0..<columnCount).map { column in
                    let cell: TranscriptInlineContent = cells.indices.contains(column) ? cells[column] : ""
                    return TranscriptTableLayout.longestWord(in: cell.attributed, size: 13 * scale,
                                                             weight: row == 0 ? .semibold : .regular)
                }
            }
            self.headers = headers
            self.rows = rows
            self.scale = scale
            values = computed
            return computed
        }
    }

    var body: some View {
        if isExpanded {
            grid(maximumColumnWidth: 520 * interfaceScale, words: longestWords)
                .textSelection(.enabled)
        } else {
            compact
        }
    }

    private var compact: some View {
        let words = longestWords
        return ViewThatFits(in: .horizontal) {
            grid(maximumColumnWidth: nil, words: words)
            ScrollView(.horizontal) {
                grid(maximumColumnWidth: TranscriptTableWidths.widestScrollingColumn * interfaceScale, words: words)
            }
            .modifier(TranscriptScrollEdgeFade())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(ParityTheme.separator) }
        .overlay(alignment: .topTrailing) {
            if isHovering || revealsActions {
                HStack(spacing: 2) {
                    TranscriptBlockButton(systemName: "doc.on.doc", title: L10n.string("Copy table"), action: copy)
                    TranscriptBlockButton(systemName: "arrow.up.left.and.arrow.down.right", title: L10n.string("Expand table"),
                                          action: expand)
                }
                .padding(4)
                .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(ParityTheme.separator) }
                .padding(6)
            }
        }
        .pointerHover { isHovering = $0 }
        .contextMenu {
            Button(L10n.string("Copy table"), action: copy)
            Button(L10n.string("Expand table"), action: expand)
        }
        .conversationFindAnchor(findAnchorFraction)
        .accessibilityActions {
            Button(L10n.string("Copy table"), action: copy)
            Button(L10n.string("Expand table"), action: expand)
        }
        .sheet(isPresented: $showsExpanded, onDismiss: {
            focusBookmark?.restore()
            focusBookmark = nil
        }) {
            VStack(spacing: 0) {
                HStack {
                    Text(L10n.string("Table")).font(.yardlet(.headline, scale: interfaceScale))
                    Spacer()
                    Button(L10n.string("Copy table"), action: copy)
                    Button(L10n.string("Done")) { showsExpanded = false }
                        .keyboardShortcut(MacShortcut.dismiss.binding)
                }
                .padding(14)
                Divider()
                ScrollView([.horizontal, .vertical]) {
                    TranscriptMarkdownTable(headers: headers, rows: rows, alignments: alignments, path: path, isExpanded: true, copy: copy)
                        .padding(14)
                }
            }
            .frame(minWidth: 520, idealWidth: 860, minHeight: 300, idealHeight: 560)
        }
    }

    private func expand() {
        focusBookmark = WindowFocusBookmark(window: NSApp.keyWindow)
        pauseFollowing()
        showsExpanded = true
    }

    private func grid(maximumColumnWidth: CGFloat?, words: [[CGFloat]]) -> some View {
        TranscriptTableLayout(columns: columnCount, maximumColumnWidth: maximumColumnWidth,
                              minimumColumnWidth: TranscriptTableWidths.minimumColumn * interfaceScale) {
            ForEach(0..<columnCount, id: \.self) { column in
                cell(value(in: headers, at: column), row: nil, column: column)
                    .padding(.bottom, 8)
                    .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
                    .layoutValue(key: TranscriptTableLayout.LongestWord.self, value: words[0][column])
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                ForEach(0..<columnCount, id: \.self) { column in
                    cell(value(in: row, at: column), row: index, column: column)
                        .layoutValue(key: TranscriptTableLayout.LongestWord.self, value: words[index + 1][column])
                }
            }
        }
        .padding(10)
    }

    private var findAnchorFraction: Double? {
        guard findSlot?.query != nil, case let .cell(cellPath, row, _)? = findSlot?.active?.key,
              cellPath == path else { return nil }
        return (Double(row.map { $0 + 1 } ?? 0) + 0.5) / Double(rows.count + 1)
    }

    private func cell(_ text: TranscriptInlineContent, row: Int?, column: Int) -> some View {
        TranscriptInlineMarkdownText(
            text: text, font: .system(size: 13 * interfaceScale, weight: row == nil ? .semibold : .regular),
            findKey: .cell(path, row: row, column: column), placesFindAnchor: false
        )
        .multilineTextAlignment(textAlignment(column))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: cellAlignment(column))
    }

    private var longestWords: [[CGFloat]] {
        measuredWords.words(headers: headers, rows: rows, scale: interfaceScale)
    }

    private var columnCount: Int {
        headers.count
    }

    private func horizontalAlignment(_ column: Int) -> HorizontalAlignment {
        switch alignments.indices.contains(column) ? alignments[column] : .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private func cellAlignment(_ column: Int) -> Alignment {
        Alignment(horizontal: horizontalAlignment(column), vertical: .top)
    }

    private func textAlignment(_ column: Int) -> TextAlignment {
        switch alignments.indices.contains(column) ? alignments[column] : .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private func value(in row: [TranscriptInlineContent], at index: Int) -> TranscriptInlineContent {
        row.indices.contains(index) ? row[index] : ""
    }
}

struct TranscriptRenderWindow: Equatable, Sendable {
    static let chunkCharacterLimit = 32_000
    static let chunkLineLimit = 80

    let text: String
    let hasMore: Bool
    let isWindowed: Bool

    init(text: String, characterLimit: Int, lineLimit: Int = Self.chunkLineLimit, showsAll: Bool = false) {
        let boundedLimit = max(1, characterLimit)
        var end = text.startIndex
        var characterCount = 0
        var lineCount = 1
        while end < text.endIndex, characterCount < boundedLimit {
            if text[end].isNewline {
                if lineCount == max(1, lineLimit) { break }
                lineCount += 1
            }
            characterCount += 1
            text.formIndex(after: &end)
        }
        isWindowed = end != text.endIndex
        hasMore = isWindowed && !showsAll
        self.text = hasMore
            ? String(text[..<end]) + "\n\n…"
            : text
    }
}

private struct TranscriptScrollEdgeFade: ViewModifier {
    private struct Edges: Equatable {
        var leading = false
        var trailing = false
    }

    @State private var edges = Edges()
    private let width: CGFloat = 32

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Edges.self) { geometry in
                Edges(leading: geometry.contentOffset.x > 1,
                      trailing: geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 1)
            } action: { _, new in
                edges = new
            }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(edges.leading ? 0 : 1), .black], startPoint: .leading,
                                   endPoint: .trailing)
                        .frame(width: width)
                    Rectangle()
                    LinearGradient(colors: [.black, .black.opacity(edges.trailing ? 0 : 1)], startPoint: .leading,
                                   endPoint: .trailing)
                        .frame(width: width)
                }
            }
    }
}

struct TranscriptBlockButton: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let systemName: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11 * interfaceScale, weight: .medium))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .parityPointer()
        .accessibilityLabel(title)
        .help(title)
    }
}

enum TranscriptTableCopy {
    static func markdown(headers: [TranscriptInlineContent], rows: [[TranscriptInlineContent]],
                         alignments: [TranscriptTableAlignment]) -> String {
        func cell(_ text: TranscriptInlineContent) -> String {
            text.plainText.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
        }
        func line(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        let rule = headers.indices.map { column -> String in
            switch alignments.indices.contains(column) ? alignments[column] : .leading {
            case .leading: "---"
            case .center: ":---:"
            case .trailing: "---:"
            }
        }
        let body = rows.map { row in line(headers.indices.map { row.indices.contains($0) ? cell(row[$0]) : "" }) }
        return ([line(headers.map(cell)), line(rule)] + body).joined(separator: "\n")
    }

    static func html(headers: [TranscriptInlineContent], rows: [[TranscriptInlineContent]]) -> String {
        func escaped(_ text: TranscriptInlineContent) -> String {
            text.plainText.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let head = headers.map { "<th>\(escaped($0))</th>" }.joined()
        let body = rows.map { row in
            "<tr>" + headers.indices.map { "<td>\(row.indices.contains($0) ? escaped(row[$0]) : "")</td>" }.joined() + "</tr>"
        }.joined()
        return "<table><thead><tr>\(head)</tr></thead><tbody>\(body)</tbody></table>"
    }

    @MainActor
    static func copy(headers: [TranscriptInlineContent], rows: [[TranscriptInlineContent]],
                     alignments: [TranscriptTableAlignment], to pasteboard: NSPasteboard = TranscriptClipboard.pasteboard) {
        pasteboard.clearContents()
        pasteboard.setString(markdown(headers: headers, rows: rows, alignments: alignments), forType: .string)
        pasteboard.setString(html(headers: headers, rows: rows), forType: .html)
    }
}
