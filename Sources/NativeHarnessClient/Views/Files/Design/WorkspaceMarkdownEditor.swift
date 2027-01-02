import AppKit
import SwiftUI

struct WorkspaceMarkdownEditor: View {
    nonisolated static let maxImageBytes = 20 * 1_048_576
    nonisolated static let imageExtensions: Set<String> = NoteLibrary.imageExtensions.union(["bmp"])

    let document: WorkspaceFileDocument
    let externalChangeRevision: UUID
    let documentFolder: URL?
    var workspaceURL: URL? = nil
    let onEdit: ((String) -> Void)?
    var onAttachSelection: ((String) -> Void)?
    var focus: TaskKeyboardFocus?
    var isVisible = true

    @State private var bridge = MarkdownEditorBridge()
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                WorkspaceMarkdownTextEditor(
                    document: document,
                    externalChangeRevision: externalChangeRevision,
                    documentFolder: documentFolder,
                    workspaceURL: workspaceURL,
                    bridge: bridge,
                    minHeight: max(180, proxy.size.height - 48),
                    onEdit: onEdit,
                    onAttachSelection: onAttachSelection,
                    focus: focus,
                    isVisible: isVisible
                )
                .overlay(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        ForEach(bridge.visibleBlocks) { placed in
                            MarkdownRichBlockOverlay(block: placed.block) {
                                bridge.editBlock(placed.block)
                            }
                            .frame(width: max(200, proxy.size.width - 48), alignment: .leading)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                bridge.setMeasuredHeight(height, for: placed.block.id)
                            }
                            .offset(y: placed.rect.minY)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    nonisolated static func safeImageURL(
        for source: String,
        documentFolder: URL,
        workspaceURL: URL?,
        defaults: UserDefaults = .yardlet,
        extraWritableRoots: [URL] = [],
        fileManager: FileManager = .default
    ) -> URL? {
        guard !source.isEmpty, !source.contains("\\") else { return nil }
        guard let url = URL(string: source, relativeTo: documentFolder)?.absoluteURL,
              url.isFileURL else { return nil }
        if let host = url.host, !host.isEmpty, host != "localhost" { return nil }
        let standardized = url.standardizedFileURL
        guard DiskLook.isQuick(standardized) else { return nil }
        guard imageExtensions.contains(standardized.pathExtension.lowercased()) else { return nil }
        let nativePath = standardized.path(percentEncoded: false)
        guard let attrs = try? fileManager.attributesOfItem(atPath: nativePath),
              attrs[.type] as? FileAttributeType == .typeRegular else { return nil }
        if let size = (attrs[.size] as? NSNumber)?.intValue, size <= 0 || size > maxImageBytes {
            return nil
        }
        if let workspaceURL {
            let insideWorkspace = (try? WorkspaceFileLocation.resolve(standardized, in: workspaceURL)) != nil
            let allowedOutside = WorkspaceFileEditPolicy.allowsOutsideEditing(
                of: standardized,
                defaults: defaults,
                extraWritableRoots: extraWritableRoots
            )
            guard insideWorkspace || allowedOutside else { return nil }
        } else {
            guard (try? WorkspaceFileLocation.resolve(standardized, in: documentFolder)) != nil else { return nil }
        }
        return standardized
    }
}

@MainActor
@Observable
final class MarkdownEditorBridge {
    struct PlacedBlock: Identifiable, Equatable {
        let block: MarkdownRichBlock
        let rect: CGRect
        var id: Int { block.id }
    }

    var visibleBlocks: [PlacedBlock] = []
    @ObservationIgnored weak var textView: NoteTextView?
    @ObservationIgnored var measuredHeights: [Int: CGFloat] = [:]
    @ObservationIgnored var onHeightsChanged: (() -> Void)?

    func setMeasuredHeight(_ height: CGFloat, for blockID: Int) {
        let rounded = ceil(height)
        guard abs((measuredHeights[blockID] ?? 0) - rounded) > 1 else { return }
        measuredHeights[blockID] = rounded
        onHeightsChanged?()
    }

    func editBlock(_ block: MarkdownRichBlock) {
        guard let textView else { return }
        let length = (textView.string as NSString).length
        let location = min(block.range.location, length)
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: location, length: 0))
    }
}

private struct WorkspaceMarkdownTextEditor: NSViewRepresentable {
    let document: WorkspaceFileDocument
    let externalChangeRevision: UUID
    let documentFolder: URL?
    let workspaceURL: URL?
    let bridge: MarkdownEditorBridge
    let minHeight: CGFloat
    let onEdit: ((String) -> Void)?
    let onAttachSelection: ((String) -> Void)?
    let focus: TaskKeyboardFocus?
    let isVisible: Bool

    func makeCoordinator() -> Coordinator { Coordinator(bridge: bridge) }

    func makeNSView(context: Context) -> NoteTextView {
        let view = NoteTextView.make()
        view.setAccessibilityLabel(document.path)
        context.coordinator.attach(view)
        return view
    }

    func updateNSView(_ view: NoteTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onEdit = onEdit
        coordinator.onAttachSelection = onAttachSelection
        coordinator.documentFolder = documentFolder
        coordinator.workspaceURL = workspaceURL
        coordinator.bridge = bridge
        bridge.textView = view
        bridge.onHeightsChanged = { [weak coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.restyle(view)
        }
        if !isVisible, let window = view.window, window.firstResponder === view {
            window.makeFirstResponder(nil)
        }
        view.isHidden = !isVisible
        view.isEditable = isVisible && onEdit != nil
        let palette = NotePalette(context.environment)
        var needsStyle = palette != view.palette
        view.palette = palette
        let swappedDocument = coordinator.documentID != document.id
        let externalUpdate = coordinator.externalChangeRevision != externalChangeRevision && view.string != document.text
        let revisionSync = !swappedDocument && !externalUpdate
            && coordinator.documentRevision != document.revision && view.string != document.text
        if swappedDocument || externalUpdate || revisionSync {
            coordinator.documentID = document.id
            coordinator.documentRevision = document.revision
            coordinator.externalChangeRevision = externalChangeRevision
            view.discardComposition()
            coordinator.isApplying = true
            let previousSelection = view.selectedRange()
            if revisionSync {
                let fullRange = NSRange(location: 0, length: (view.string as NSString).length)
                if view.shouldChangeText(in: fullRange, replacementString: document.text) {
                    view.textStorage?.replaceCharacters(in: fullRange, with: document.text)
                    view.didChangeText()
                } else {
                    view.string = document.text
                }
            } else {
                view.string = document.text
            }
            if swappedDocument {
                view.undoManager?.removeAllActions(withTarget: view.textStorage as Any)
                view.setSelectedRange(NSRange(location: 0, length: 0))
                bridge.measuredHeights = [:]
            } else {
                let total = (view.string as NSString).length
                let loc = min(previousSelection.location, total)
                view.setSelectedRange(NSRange(location: loc, length: min(previousSelection.length, total - loc)))
            }
            coordinator.isApplying = false
            needsStyle = true
        } else {
            coordinator.documentRevision = document.revision
            coordinator.externalChangeRevision = externalChangeRevision
        }
        if needsStyle { coordinator.restyle(view) }
        if isVisible, let request = focus?.request, request.target == .files {
            DispatchQueue.main.async { [weak view] in
                guard let view, !view.isHiddenOrHasHiddenAncestor, let window = view.window, focus?.consume(request) == true else { return }
                window.makeFirstResponder(view)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NoteTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 600
        if let container = nsView.textContainer, container.size.width != width {
            container.size = NSSize(width: width, height: .greatestFiniteMagnitude)
            context.coordinator.restyle(nsView)
        }
        return CGSize(width: width, height: max(nsView.contentHeight, minHeight, 24))
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var bridge: MarkdownEditorBridge
        var documentID: UUID?
        var documentRevision: UUID?
        var externalChangeRevision: UUID?
        var documentFolder: URL?
        var workspaceURL: URL?
        var onEdit: ((String) -> Void)?
        var onAttachSelection: ((String) -> Void)?
        var isApplying = false
        private var imageCache: [String: NSImage] = [:]

        init(bridge: MarkdownEditorBridge) {
            self.bridge = bridge
            super.init()
        }

        func attach(_ view: NoteTextView) {
            view.delegate = self
            view.onToggleTask = { [weak self, weak view] location in
                guard let self, let view else { return }
                self.toggleTask(in: view, at: location)
            }
            view.onCompositionEnd = { [weak self, weak view] in
                guard let self, let view else { return }
                self.sync(view)
            }
            bridge.textView = view
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NoteTextView else { return }
            sync(view)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NoteTextView, !isApplying, !view.hasMarkedText() else { return }
            restyle(view)
        }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            guard let onAttachSelection, view.selectedRange().length > 0 else { return menu }
            let selected = (view.string as NSString).substring(with: view.selectedRange())
            guard !selected.isEmpty else { return menu }
            menu.insertItem(ActionMenuItem(L10n.string("Attach Selection to Message"), action: { onAttachSelection(selected) }), at: 0)
            menu.insertItem(.separator(), at: 1)
            return menu
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)), let view = textView as? NoteTextView,
                  !view.hasMarkedText() else { return false }
            let caret = view.selectedRange()
            guard caret.length == 0,
                  let line = view.lines.first(where: { NSLocationInRange(caret.location, $0.range) || caret.location == NSMaxRange($0.range) }),
                  let next = NoteMarkdown.continuation(of: line, in: view.string, caret: caret) else { return false }
            view.insertText(next.replacement, replacementRange: next.range)
            return true
        }

        private func sync(_ view: NoteTextView) {
            guard !isApplying, !view.hasMarkedText() else { return }
            restyle(view)
            onEdit?(view.string)
        }

        private func toggleTask(in view: NoteTextView, at location: Int) {
            guard view.isEditable else { return }
            view.discardComposition()
            guard let change = NoteMarkdown.toggledTask(in: view.string, at: location) else { return }
            let kept = view.selectedRange()
            if view.shouldChangeText(in: change.range, replacementString: change.replacement) {
                view.textStorage?.replaceCharacters(in: change.range, with: change.replacement)
                view.didChangeText()
                view.setSelectedRange(kept)
            }
        }

        func restyle(_ view: NoteTextView) {
            guard let storage = view.textStorage, !view.hasMarkedText() else { return }
            let text = view.string
            let lines = NoteMarkdown.lines(in: text)
            view.lines = lines
            view.images = loadImages(for: lines)
            let selection = view.selectedRange()
            let isFocused = view.window?.firstResponder === view
            let effectiveCaret = isFocused ? selection : NSRange(location: NSNotFound, length: 0)
            let richBlocks = MarkdownRichBlocks.blocks(in: text)
            let renderedBlocks = richBlocks.filter { !isFocused || !caretIntersects(selection, range: $0.range) }
            let width = view.textContainer?.size.width ?? 600

            var reservations: [NoteStyler.Reservation] = lines.compactMap { line in
                guard case .image = line.kind, let image = view.images[line.range.location] else { return nil }
                return NoteStyler.Reservation(location: line.range.location, height: NoteTextView.imageHeight(image, width: width) + 14)
            }

            let hiddenRanges = renderedBlocks.map(\.range)
            isApplying = true
            NoteStyler.style(storage, lines: lines, palette: view.palette, caret: effectiveCaret,
                             hidden: nil, reservations: reservations, hiddenRanges: hiddenRanges)
            var adjusted = false
            for block in renderedBlocks {
                if let rawRect = view.rect(of: block.range),
                   let measured = bridge.measuredHeights[block.id],
                   measured > rawRect.height + 2 {
                    let endLoc = max(block.range.location, NSMaxRange(block.range) - 1)
                    reservations.append(.init(location: endLoc, height: ceil(measured - rawRect.height + 8)))
                    adjusted = true
                }
            }
            if adjusted {
                NoteStyler.style(storage, lines: lines, palette: view.palette, caret: effectiveCaret,
                                 hidden: nil, reservations: reservations, hiddenRanges: hiddenRanges)
            }
            view.typingAttributes = NoteStyler.attributes(size: NoteStyler.body, weight: .regular, color: view.palette.text,
                                                          scale: view.palette.scale)
            isApplying = false
            view.invalidateIntrinsicContentSize()
            view.needsDisplay = true
            view.window?.invalidateCursorRects(for: view)

            var placed: [MarkdownEditorBridge.PlacedBlock] = []
            var bottom: CGFloat = 0
            for block in renderedBlocks {
                if let rect = view.rect(of: block.range) {
                    placed.append(.init(block: block, rect: rect))
                    let h = bridge.measuredHeights[block.id] ?? rect.height
                    bottom = max(bottom, rect.minY + h)
                }
            }
            for line in lines {
                guard case .image = line.kind, let image = view.images[line.range.location],
                      let row = view.rect(of: line.range) else { continue }
                bottom = max(bottom, row.maxY + 6 + NoteTextView.imageHeight(image, width: width))
            }
            if view.reservedBottom != ceil(bottom) {
                view.reservedBottom = ceil(bottom)
                view.invalidateIntrinsicContentSize()
            }
            if bridge.visibleBlocks != placed {
                let bridge = bridge
                DispatchQueue.main.async { bridge.visibleBlocks = placed }
            }
        }

        private func caretIntersects(_ selection: NSRange, range: NSRange) -> Bool {
            if selection.length == 0 {
                return selection.location >= range.location && selection.location <= NSMaxRange(range)
            }
            return NSIntersectionRange(selection, range).length > 0
        }

        private func loadImages(for lines: [NoteLine]) -> [Int: NSImage] {
            guard let folder = documentFolder else { return [:] }
            var found: [Int: NSImage] = [:]
            for line in lines {
                guard case let .image(source) = line.kind else { continue }
                if let cached = imageCache[source] {
                    found[line.range.location] = cached
                } else if let url = WorkspaceMarkdownEditor.safeImageURL(
                    for: source,
                    documentFolder: folder,
                    workspaceURL: workspaceURL
                ), let image = NSImage(contentsOf: url) {
                    imageCache[source] = image
                    found[line.range.location] = image
                }
            }
            return found
        }
    }
}

private struct MarkdownRichBlockOverlay: View {
    let block: MarkdownRichBlock
    let onTap: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Group {
            switch block.kind {
            case let .table(headers, rows):
                tableView(headers: headers, rows: rows)
            case let .math(expression):
                mathView(expression)
            case let .mermaid(source):
                TranscriptMermaidBlock(
                    text: source,
                    findKey: .block([block.id]),
                    copyPayload: { source }
                )
            case let .html(source):
                htmlView(source)
            }
        }
        .background(ParityTheme.canvas)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .help(L10n.string("Click to edit Markdown source"))
    }

    private func tableView(headers: [String], rows: [[String]]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            tableRow(headers, isHeader: true)
            DesignRule()
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { DesignRule() }
                tableRow(row, isHeader: false)
            }
        }
        .padding(.vertical, 2)
    }

    private func tableRow(_ cells: [String], isHeader: Bool) -> some View {
        HStack(spacing: 12) {
            ForEach(Array(cells.enumerated()), id: \.offset) { index, cell in
                Text(cell)
                    .font(.parity(.control, weight: isHeader ? .medium : .regular, scale: scale))
                    .foregroundStyle(isHeader ? ParityTheme.text2 : ParityTheme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(2)
            }
        }
        .frame(minHeight: 34 * scale)
    }

    private func mathView(_ expression: String) -> some View {
        Text(expression)
            .font(.system(size: 15 * scale, design: .serif).italic())
            .foregroundStyle(ParityTheme.text)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 12)
            .padding(.horizontal, 14)
            .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous))
    }

    private func htmlView(_ source: String) -> some View {
        let plain = source.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return VStack(alignment: .leading, spacing: 4) {
            Text(plain.isEmpty ? source : plain)
                .font(.parity(.body, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous))
    }
}
