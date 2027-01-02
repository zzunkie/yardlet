import AppKit
import Observation
import SwiftUI

enum MailFormattingCommand: Equatable {
    case bold
    case italic
    case link(URL)
    case bulletList
    case numberList
    case inlineImage(MailInlineImage)
}

@MainActor @Observable
final class MailRichTextController {
    var isBold = false
    var isItalic = false
    var isBulletList = false
    var isNumberList = false
    var selectedLinkURL: URL?
    var selectedText = ""
    @ObservationIgnored var onCommand: ((MailFormattingCommand) -> Void)?
    @ObservationIgnored var onOpenLinkPrompt: (() -> Void)?

    func apply(_ command: MailFormattingCommand) {
        onCommand?(command)
    }
}

struct MailRichTextEditor: NSViewRepresentable {
    let compositionID: UUID
    let syncRevision: Int
    var hasAIUndo: Bool = false
    let composition: MailComposition
    let controller: MailRichTextController
    let scale: CGFloat
    let minHeight: CGFloat
    let maxHeight: CGFloat?
    let onChange: (_ plain: String, _ html: String?, _ inlineImages: [MailInlineImage]) -> Void
    let onAttachFiles: ([URL]) -> Void
    let onPasteImage: (Data) -> Void
    let onFallbackUndo: () -> Bool
    @Binding var measuredHeight: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true

        let textView = MailComposeTextView.make()
        textView.delegate = context.coordinator
        textView.onAttachFiles = { context.coordinator.parent.onAttachFiles($0) }
        textView.onPasteImage = { context.coordinator.parent.onPasteImage($0) }
        textView.onFallbackUndo = { context.coordinator.parent.onFallbackUndo() }
        textView.onOpenLinkShortcut = { context.coordinator.parent.controller.onOpenLinkPrompt?() }
        textView.onDidMutateRichText = { context.coordinator.exportFromEditor() }
        textView.editorScale = scale

        scroll.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.bindController()
        context.coordinator.loadComposition(composition, compositionID: compositionID, syncRevision: syncRevision,
                                            registerUndo: false)
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        textView.editorScale = scale
        context.coordinator.bindController()
        if context.coordinator.loadedCompositionID != compositionID {
            context.coordinator.loadComposition(composition, compositionID: compositionID, syncRevision: syncRevision,
                                                registerUndo: false, registerAIUndo: hasAIUndo)
        } else if context.coordinator.loadedRevision != syncRevision {
            context.coordinator.loadComposition(composition, compositionID: compositionID, syncRevision: syncRevision,
                                                registerUndo: !hasAIUndo && !context.coordinator.loadedWithAIUndo,
                                                registerAIUndo: hasAIUndo)
        }
        context.coordinator.updateHeight()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MailRichTextEditor
        weak var textView: MailComposeTextView?
        var loadedCompositionID: UUID?
        var loadedRevision: Int = -1
        var loadedWithAIUndo = false
        private var isUpdating = false

        init(parent: MailRichTextEditor) {
            self.parent = parent
        }

        func bindController() {
            parent.controller.onCommand = { [weak self] command in
                self?.textView?.applyFormatting(command)
            }
        }

        func loadComposition(_ composition: MailComposition, compositionID: UUID, syncRevision: Int,
                             registerUndo: Bool, registerAIUndo: Bool = false) {
            guard let textView, let storage = textView.textStorage else { return }
            isUpdating = true
            defer { isUpdating = false }
            let attributed = MailRichTextConverter.attributedString(
                from: composition, scale: parent.scale, textColor: .labelColor, linkColor: .linkColor
            )
            if registerAIUndo {
                storage.setAttributedString(attributed)
                textView.undoManager?.removeAllActions()
                textView.undoManager?.registerUndo(withTarget: self) { coordinator in
                    _ = coordinator.parent.onFallbackUndo()
                }
                loadedWithAIUndo = true
            } else if registerUndo {
                let fullRange = NSRange(location: 0, length: storage.length)
                if textView.shouldChangeText(in: fullRange, replacementString: attributed.string) {
                    storage.setAttributedString(attributed)
                    textView.didChangeText()
                }
                loadedWithAIUndo = false
            } else {
                storage.setAttributedString(attributed)
                textView.undoManager?.removeAllActions()
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                loadedWithAIUndo = false
            }
            textView.typingAttributes = MailRichTextConverter.baseAttributes(scale: parent.scale, textColor: .labelColor)
            loadedCompositionID = compositionID
            loadedRevision = syncRevision
            syncSelectionState()
            updateHeight()
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdating else { return }
            exportFromEditor()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            syncSelectionState()
        }

        func exportFromEditor() {
            guard !isUpdating, let textView, !textView.hasMarkedText() else { return }
            let exported = MailRichTextConverter.export(textView.attributedString())
            parent.onChange(exported.plain, exported.html, exported.inlineImages)
            syncSelectionState()
            updateHeight()
        }

        func syncSelectionState() {
            guard let textView else { return }
            let range = textView.selectedRange()
            let attributes: [NSAttributedString.Key: Any]
            if range.length > 0, let storage = textView.textStorage, range.location < storage.length {
                attributes = storage.attributes(at: range.location, effectiveRange: nil)
            } else {
                attributes = textView.typingAttributes
            }
            let font = attributes[.font] as? NSFont
            parent.controller.isBold = font.map(MailRichTextConverter.isBold) ?? false
            parent.controller.isItalic = font.map(MailRichTextConverter.isItalic) ?? false
            let nsString = textView.string as NSString
            let lineRange = nsString.lineRange(for: NSRange(location: min(range.location, nsString.length), length: 0))
            let lineText = nsString.substring(with: lineRange)
            parent.controller.isBulletList = lineText.hasPrefix("• ")
            parent.controller.isNumberList = lineText.range(of: #"^\d+\.\s+"#, options: .regularExpression) != nil
            if let link = attributes[.link] as? URL {
                parent.controller.selectedLinkURL = link
            } else if let linkString = attributes[.link] as? String {
                parent.controller.selectedLinkURL = URL(string: linkString)
            } else {
                parent.controller.selectedLinkURL = nil
            }
            if range.length > 0, NSMaxRange(range) <= nsString.length {
                parent.controller.selectedText = nsString.substring(with: range)
            } else {
                parent.controller.selectedText = ""
            }
        }

        func updateHeight() {
            guard let textView else { return }
            let content = max(parent.minHeight, textView.contentHeight + 8)
            let clamped = parent.maxHeight.map { min($0, content) } ?? content
            if abs(parent.measuredHeight - clamped) > 1 {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.measuredHeight = clamped
                }
            }
        }
    }
}

final class MailComposeTextView: NSTextView {
    var editorScale: CGFloat = 1
    var onAttachFiles: (([URL]) -> Void)?
    var onPasteImage: ((Data) -> Void)?
    var onFallbackUndo: (() -> Bool)?
    var onOpenLinkShortcut: (() -> Void)?
    var onDidMutateRichText: (() -> Void)?

    static func make() -> MailComposeTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)

        let view = MailComposeTextView(frame: .zero, textContainer: container)
        view.isRichText = true
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainerInset = NSSize(width: 0, height: 4)
        view.isContinuousSpellCheckingEnabled = true
        view.isGrammarCheckingEnabled = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.setAccessibilityLabel(L10n.string("Message"))
        return view
    }

    var contentHeight: CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        let extra = layoutManager.extraLineFragmentRect.height
        return ceil(max(used.maxY, layoutManager.extraLineFragmentRect.maxY, extra) + textContainerInset.height * 2)
    }

    override func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onAttachFiles?(urls)
            return
        }
        let hasText = (pasteboard.string(forType: .string)?.isEmpty == false)
            || (pasteboard.string(forType: .html)?.isEmpty == false)
            || pasteboard.data(forType: .rtf) != nil
        if !hasText, let png = Self.imageData(from: pasteboard) {
            onPasteImage?(png)
            return
        }
        insertNormalizedPaste(from: pasteboard, plainOnly: false)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        insertNormalizedPaste(from: .general, plainOnly: true)
    }

    private func insertNormalizedPaste(from pasteboard: NSPasteboard, plainOnly: Bool) {
        guard let normalized = MailRichTextConverter.normalizedFromPasteboard(
            pasteboard, plainOnly: plainOnly, scale: editorScale, textColor: .labelColor, linkColor: .linkColor
        ) else { return }
        let range = selectedRange()
        guard shouldChangeText(in: range, replacementString: normalized.string) else { return }
        textStorage?.replaceCharacters(in: range, with: normalized)
        setSelectedRange(NSRange(location: range.location + normalized.length, length: 0))
        didChangeText()
        onDidMutateRichText?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == [.command, .shift, .option], key == "v" {
            pasteAsPlainText(nil)
            return true
        }
        if flags == .command {
            switch key {
            case "b":
                applyFormatting(.bold)
                return true
            case "i":
                applyFormatting(.italic)
                return true
            case "k":
                onOpenLinkShortcut?()
                return true
            case "z":
                if undoManager?.canUndo == true {
                    undoManager?.undo()
                    return true
                }
                if onFallbackUndo?() == true { return true }
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    func applyFormatting(_ command: MailFormattingCommand) {
        guard let storage = textStorage else { return }
        let range = selectedRange()
        switch command {
        case .bold:
            toggleTrait(.boldFontMask, in: range, storage: storage)
        case .italic:
            toggleTrait(.italicFontMask, in: range, storage: storage)
        case let .link(url):
            if range.length > 0 {
                guard shouldChangeText(in: range, replacementString: (string as NSString).substring(with: range)) else { return }
                storage.addAttributes([
                    .link: url,
                    .foregroundColor: NSColor.linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                ], range: range)
                didChangeText()
            } else {
                var attrs = MailRichTextConverter.baseAttributes(scale: editorScale, textColor: .linkColor)
                attrs[.link] = url
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                let inserted = NSAttributedString(string: url.absoluteString, attributes: attrs)
                guard shouldChangeText(in: range, replacementString: inserted.string) else { return }
                storage.replaceCharacters(in: range, with: inserted)
                setSelectedRange(NSRange(location: range.location + inserted.length, length: 0))
                didChangeText()
            }
            onDidMutateRichText?()
        case .bulletList:
            toggleListPrefix(numbered: false, in: range, storage: storage)
        case .numberList:
            toggleListPrefix(numbered: true, in: range, storage: storage)
        case let .inlineImage(image):
            let attachment = MailRichTextConverter.inlineAttachment(for: image)
            guard shouldChangeText(in: range, replacementString: attachment.string) else { return }
            storage.replaceCharacters(in: range, with: attachment)
            setSelectedRange(NSRange(location: range.location + attachment.length, length: 0))
            didChangeText()
            onDidMutateRichText?()
        }
    }

    private func toggleTrait(_ trait: NSFontTraitMask, in range: NSRange, storage: NSTextStorage) {
        let manager = NSFontManager.shared
        if range.length == 0 {
            let current = (typingAttributes[.font] as? NSFont) ?? MailRichTextConverter.bodyFont(scale: editorScale)
            let hasTrait = manager.traits(of: current).contains(trait)
            let next = hasTrait ? manager.convert(current, toNotHaveTrait: trait) : manager.convert(current, toHaveTrait: trait)
            typingAttributes[.font] = next
            onDidMutateRichText?()
            return
        }
        guard shouldChangeText(in: range, replacementString: (string as NSString).substring(with: range)) else { return }
        let startFont = (storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
            ?? MailRichTextConverter.bodyFont(scale: editorScale)
        let shouldRemove = manager.traits(of: startFont).contains(trait)
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: range, options: []) { value, subRange, _ in
            let font = (value as? NSFont) ?? MailRichTextConverter.bodyFont(scale: editorScale)
            let next = shouldRemove ? manager.convert(font, toNotHaveTrait: trait) : manager.convert(font, toHaveTrait: trait)
            storage.addAttribute(.font, value: next, range: subRange)
        }
        storage.endEditing()
        didChangeText()
        onDidMutateRichText?()
    }

    private func toggleListPrefix(numbered: Bool, in range: NSRange, storage: NSTextStorage) {
        let nsString = storage.string as NSString
        let lineRange = nsString.lineRange(for: range)
        let text = nsString.substring(with: lineRange)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let trailingNewline = text.hasSuffix("\n")
        let effective = trailingNewline ? Array(lines.dropLast()) : lines
        let allHavePrefix = effective.allSatisfy { line in
            numbered ? line.range(of: #"^\d+\.\s+"#, options: .regularExpression) != nil : line.hasPrefix("• ")
        }
        let rewritten = effective.enumerated().map { index, line -> String in
            let bare: String
            if line.hasPrefix("• ") {
                bare = String(line.dropFirst(2))
            } else if let match = line.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                bare = String(line[match.upperBound...])
            } else {
                bare = line
            }
            if allHavePrefix { return bare }
            return numbered ? "\(index + 1). \(bare)" : "• \(bare)"
        }
        let joined = rewritten.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        guard shouldChangeText(in: lineRange, replacementString: joined) else { return }
        let replacement = NSAttributedString(
            string: joined,
            attributes: MailRichTextConverter.baseAttributes(scale: editorScale, textColor: .labelColor)
        )
        storage.replaceCharacters(in: lineRange, with: replacement)
        setSelectedRange(NSRange(location: lineRange.location + replacement.length, length: 0))
        didChangeText()
        onDidMutateRichText?()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let length = textStorage?.length ?? 0
        let replacement = ComposerMarkdownTextView.safeReplacementRange(replacementRange, storageLength: length)
        let marked = (string as? NSAttributedString)?.length ?? (string as? String)?.utf16.count ?? 0
        super.setMarkedText(string, selectedRange: ComposerMarkdownTextView.safeSelectedRange(selectedRange, markedLength: marked),
                            replacementRange: replacement)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let length = textStorage?.length ?? 0
        let replacement = ComposerMarkdownTextView.safeReplacementRange(replacementRange, storageLength: length)
        super.insertText(string, replacementRange: replacement)
    }

    private static func imageData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty { return png }
        if let tiff = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return png
        }
        if let image = NSImage(pasteboard: pasteboard),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return png
        }
        return nil
    }
}
