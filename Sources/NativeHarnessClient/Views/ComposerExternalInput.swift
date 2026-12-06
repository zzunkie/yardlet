import AppKit
import SwiftUI

enum ComposerExternalInput: Equatable {
    case files([URL])
    case image(Data, type: NSPasteboard.PasteboardType)

    static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff]

    static func read(from pasteboard: NSPasteboard, isPaste: Bool) -> ComposerExternalInput? {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty { return .files(urls) }
        if isPaste, pasteboard.availableType(from: [.string]) != nil { return nil }
        for type in imageTypes {
            if let data = pasteboard.data(forType: type), !data.isEmpty { return .image(data, type: type) }
        }
        return nil
    }

    static func canRead(from pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || pasteboard.availableType(from: imageTypes) != nil
    }

    static func pngData(_ data: Data, type: NSPasteboard.PasteboardType) -> Data? {
        if type == .png { return data }
        return NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    static func isPasteShortcut(_ event: NSEvent) -> Bool {
        event.type == .keyDown && MacShortcut.pasteAttachment.matches(MacShortcutEvent(event))
    }
}

struct ComposerExternalInputTarget: NSViewRepresentable {
    @Binding var isTargeted: Bool
    let onInput: (ComposerExternalInput) -> Void
    var onDeleteInEmptyText: (() -> Bool)? = nil

    func makeNSView(context: Context) -> ComposerExternalInputView {
        let view = ComposerExternalInputView()
        view.onInput = onInput
        view.onTargetChange = { isTargeted = $0 }
        view.onDeleteInEmptyText = onDeleteInEmptyText
        return view
    }

    func updateNSView(_ view: ComposerExternalInputView, context: Context) {
        view.onInput = onInput
        view.onTargetChange = { isTargeted = $0 }
        view.onDeleteInEmptyText = onDeleteInEmptyText
    }

    static func dismantleNSView(_ view: ComposerExternalInputView, coordinator: ()) {
        view.stopMonitoringPaste()
    }
}

final class ComposerExternalInputView: NSView {
    var onInput: (ComposerExternalInput) -> Void = { _ in }
    var onTargetChange: (Bool) -> Void = { _ in }
    var onDeleteInEmptyText: (() -> Bool)?
    private var pasteMonitor: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL] + ComposerExternalInput.imageTypes)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopMonitoringPaste()
        guard window != nil else { return }
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.handlePaste(event) || self.handleDeleteInEmptyText(event) else { return event }
            return nil
        }
    }

    func handleDeleteInEmptyText(_ event: NSEvent) -> Bool {
        guard let onDeleteInEmptyText, event.type == .keyDown, MacShortcut.leaveBash.matches(MacShortcutEvent(event)),
              let window, event.window === window,
              let editor = window.firstResponder as? NSTextView, editor.isEditable, editor.string.isEmpty,
              !editor.hasMarkedText(), owns(editor) else { return false }
        return onDeleteInEmptyText()
    }

    func stopMonitoringPaste() {
        if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
        pasteMonitor = nil
    }

    func handlePaste(_ event: NSEvent, pasteboard: NSPasteboard = .general) -> Bool {
        guard ComposerExternalInput.isPasteShortcut(event), let window, event.window === window,
              let editor = window.firstResponder as? NSTextView, editor.isEditable,
              !editor.hasMarkedText(), owns(editor),
              let input = ComposerExternalInput.read(from: pasteboard, isPaste: true) else { return false }
        onInput(input)
        return true
    }

    func owns(_ editor: NSTextView) -> Bool {
        let field = (editor.delegate as? NSView) ?? editor.enclosingScrollView ?? editor
        guard field.window === window else { return false }
        let frame = field.convert(field.bounds, to: nil)
        return convert(bounds, to: nil).contains(NSPoint(x: frame.midX, y: frame.midY))
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = dragOperation(for: sender)
        onTargetChange(operation != [])
        return operation
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragOperation(for: sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onTargetChange(false)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onTargetChange(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onTargetChange(false)
        guard let input = ComposerExternalInput.read(from: sender.draggingPasteboard, isPaste: false) else { return false }
        onInput(input)
        return true
    }

    private func dragOperation(for sender: any NSDraggingInfo) -> NSDragOperation {
        ComposerExternalInput.canRead(from: sender.draggingPasteboard) ? .copy : []
    }
}

struct ComposerDropHighlight: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityTheme.composerCornerRadius)
        shape.fill(ParityTheme.input.opacity(0.92))
            .overlay { shape.strokeBorder(ParityTheme.accent, lineWidth: 1.5) }
            .overlay {
                Text(L10n.string("Drop to attach"))
                    .font(.callout.weight(.medium))
                    .foregroundStyle(ParityTheme.accent)
            }
            .allowsHitTesting(false)
    }
}
