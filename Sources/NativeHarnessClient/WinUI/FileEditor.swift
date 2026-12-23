import Foundation
import UWP
import WinAppSDK
import WinSDK
import WinUI

@MainActor
final class FileEditor {
    let box = RichEditBox()
    var onEdit: @MainActor (String) -> Void = { _ in }
    var onSave: @MainActor () -> Void = {}
    var onLines: @MainActor (Int) -> Void = { _ in }
    private let text: EditableFileText
    private var current: String

    init?(_ document: WorkspaceFileDocument) {
        guard document.isEditable, document.sourceDigest != nil, let text = EditableFileText(document.text) else { return nil }
        self.text = text
        current = text.shown
        ComposerParts.styleBare(box)
        box.minHeight = 0
        box.textWrapping = .noWrap
        box.isSpellCheckEnabled = false
        box.isTextPredictionEnabled = false
        box.disabledFormattingAccelerators = .all
        box.clipboardCopyFormat = .plainText
        box.verticalAlignment = .top
        try? ScrollViewer.setHorizontalScrollMode(box, .disabled)
        try? ScrollViewer.setHorizontalScrollBarVisibility(box, .disabled)
        try? ScrollViewer.setVerticalScrollMode(box, .disabled)
        try? ScrollViewer.setVerticalScrollBarVisibility(box, .disabled)
        try? AutomationProperties.setName(box, document.path)
        applyFont()
        try? box.document.setText(.none, text.shown)
        spaceLines()
        guard read() == text.shown else { return nil }
        try? box.document.clearUndoRedoHistory()
        box.textChanged.addHandler { [weak self] _, _ in self?.edited() }
        box.paste.addHandler { [weak self] _, args in
            guard let self, let args, !args.handled else { return }
            args.handled = true
            try? self.box.document.selection.paste(CF_UNICODETEXT)
        }
        box.previewKeyDown.addHandler { [weak self] _, args in self?.pressed(args) }
    }

    var lineCount: Int { EditableFileText.lineCount(of: current) }

    func applyFont() {
        box.fontFamily = CodeFont.shared.family()
        box.fontSize = CodeFont.shared.size(12)
        spaceLines()
    }

    private func spaceLines() {
        let points = Float(FileLines.height * 0.75)
        if let format = try? box.document.getDefaultParagraphFormat() {
            try? format.setLineSpacing(.exactly, points)
            try? box.document.setDefaultParagraphFormat(format)
        }
        if let format = try? box.document.getRange(0, Int32.max)?.paragraphFormat {
            try? format.setLineSpacing(.exactly, points)
        }
    }

    func focus(line: Int?) {
        _ = try? box.focus(.programmatic)
        guard let line else { return }
        let starts = [0] + current.utf16.enumerated().lazy.filter { $0.element == 13 }.map { $0.offset + 1 }
        let start = Int32(starts[min(max(1, line), starts.count) - 1])
        try? box.document.selection.setRange(start, start)
    }

    private func read() -> String {
        var words = ""
        try? box.document.getText(.none, &words)
        return text.shown(in: words)
    }

    func edited() {
        let next = read()
        guard next != current else { return }
        let lines = lineCount
        current = next
        if lineCount != lines { onLines(lineCount) }
        onEdit(text.source(from: next))
    }

    private func pressed(_ args: KeyRoutedEventArgs?) {
        guard let args, let press = TaskKeys.terminalPress(args.key.rawValue), !press.alt else { return }
        switch (Int32(press.key), press.control, press.shift) {
        case (0x53, true, false):
            args.handled = true
            onSave()
        case (VK_TAB, false, false):
            args.handled = true
            try? box.document.selection.typeText("\t")
        case (VK_RETURN, _, _) where press.control || press.shift:
            args.handled = true
            try? box.document.selection.typeText("\r")
        default: return
        }
    }
}

@MainActor
enum FileLines {
    static var height: Double { (CodeFont.shared.size(12) * 1.4).rounded() }

    static func space(_ block: TextBlock) {
        block.lineStackingStrategy = .blockLineHeight
        block.lineHeight = height
    }
}
