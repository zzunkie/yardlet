import AppKit
import QuickLookUI
import SwiftUI

struct MailAttachmentPreview: View {
    let viewer: MailAttachmentViewer
    let item: MailAttachmentViewer.Item
    var openLink: (URL) -> Void = { _ in }
    @State private var drawsPreview: Bool?
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let inner = viewer.enclosed?.viewer, let shown = inner.shown {
            AnyView(MailAttachmentPreview(viewer: inner, item: shown, openLink: openLink))
        } else {
            preview
        }
    }

    private var preview: some View {
        let url = viewer.url(of: item)
        let stage = MailAttachmentStage(viewer.fetch(of: item), mimeType: item.file.mimeType, drawsPreview: drawsPreview,
                                        readsMessages: viewer.opensEnclosed)
        return        VStack(spacing: 0) {
            header(MailAttachmentHeader(stage, isNewDesign: NewDesign.isOn))
            if let failure = viewer.saveFailure {
                Text(failure)
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.statusBad)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }
            HStack(spacing: 14) {
                turn(previous: true)
                content(stage)
                    .environment(\.mailAttachmentViewer, viewer.enclosed?.viewer)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                turn(previous: false)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 20)
        }
        .background(ParityTheme.canvas)
        .background(MailAttachmentKeys(viewer: viewer))
        .task(id: url) {
            drawsPreview = nil
            guard let url else { return }
            if viewer.opensEnclosed, MailHTMLDocument.isMessage(url, mimeType: item.file.mimeType) {
                await viewer.readEnclosed(url)
            }
            guard WorkspaceFileMedia(url) == nil, !MailHTMLDocument.forbidsQuickLook(url, mimeType: item.file.mimeType) else {
                drawsPreview = false
                return
            }
            drawsPreview = await MailAttachmentThumbnail.image(of: url, mimeType: item.file.mimeType,
                                                               size: CGSize(width: 64, height: 64), scale: displayScale) != nil
        }
    }

    private func header(_ buttons: MailAttachmentHeader) -> some View {
        HStack(spacing: 10) {
            iconButton("xmark", help: L10n.string("Close"), shortcut: MacShortcut.imageClose.binding) { viewer.close() }
            Text(item.file.name)
                .font(.parity(.body, weight: .semibold, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Text(MailAttachmentFiles.sizeText(item.file))
                .font(.parity(.control, scale: scale).monospacedDigit())
                .foregroundStyle(ParityTheme.text2)
                .fixedSize()
            Spacer(minLength: 8)
            if let position = viewer.position, position.count > 1 {
                Text(verbatim: "\(position.index + 1) / \(position.count)")
                    .font(.parity(.control, scale: scale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
                    .fixedSize()
                    .padding(.trailing, 6)
            }
            if buttons.opensElsewhere {
                button(L10n.string("Open in Another App"), prominent: false) {
                    MailAttachmentSaving.openElsewhere(item, viewer: viewer)
                }
            }
            if !MailAttachmentFiles.isTooLarge(item.file) {
                button(L10n.string("Save…"), prominent: buttons.savesProminently) { MailAttachmentSaving.save(item, viewer: viewer) }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 16)
        .frame(height: 54 * scale)
    }

    @ViewBuilder private func content(_ stage: MailAttachmentStage) -> some View {
        switch stage {
        case .drawing(let url):
            MailAttachmentPage(url: url, isDrawing: true, openLink: openLink)
                .clipShape(RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
        case .media(let media):
            WorkspaceFileMediaView(media: media)
        case .page(let url):
            MailAttachmentPage(url: url, openLink: openLink)
                .clipShape(RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
        case .message:
            if case let .message(message)? = viewer.enclosed?.phase {
                MailEnclosedMessageView(enclosed: message, openLink: openLink)
            } else {
                DesignSpinner(size: 16, label: L10n.string("In progress"))
            }
        case .quickLook(let url):
            MailQuickLook(url: url)
                .clipShape(RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
        case .looking:
            notice(title: item.file.name, detail: nil, action: nil)
        case .unsupported:
            notice(title: item.file.name, detail: L10n.string("This kind of file can't be shown here."),
                   action: (L10n.string("Open in Another App"), { MailAttachmentSaving.openElsewhere(item, viewer: viewer) }))
        case .asking:
            notice(title: item.file.name,
                   detail: MailAttachmentFiles.askingWords(item.file, oversize: viewer.isOversize(item)),
                   action: (L10n.string("Download"), { viewer.read(item, confirmed: true) }))
        case .reading(let share):
            VStack(spacing: 12) {
                MailAttachmentIcon(name: item.file.name, side: 56 * scale)
                if let share {
                    DesignMeter(label: L10n.string("Downloading"), value: share).frame(width: 220 * scale)
                } else {
                    DesignSpinner(size: 16, label: L10n.string("Downloading"))
                }
                Text(MailAttachmentFiles.sizeText(item.file))
                    .font(.parity(.caption, scale: scale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
                button(L10n.string("Cancel"), prominent: false) { viewer.cancel(item) }
            }
        case .failed(let reason):
            notice(title: L10n.string("This file could not be downloaded"), detail: reason,
                   action: (L10n.string("Try again"), { viewer.read(item, confirmed: true) }))
        case .tooLarge:
            notice(title: item.file.name,
                   detail: L10n.format("This file is %@, larger than Yardlet opens. Open the message on the service's website to get it.",
                                       MailAttachmentFiles.sizeText(item.file)),
                   action: nil)
        case .waiting:
            DesignSpinner(size: 16, label: L10n.string("Downloading"))
        }
    }

    private func notice(title: String, detail: String?, action: (String, () -> Void)?) -> some View {
        VStack(spacing: 10) {
            MailAttachmentIcon(name: item.file.name, side: 64 * scale)
            Text(title)
                .font(.parity(.body, weight: .semibold, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .multilineTextAlignment(.center)
            if let detail {
                Text(detail)
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 380 * scale)
            }
            if let action { button(action.0, prominent: true, perform: action.1).padding(.top, 4) }
        }
        .padding(24)
    }

    private func turn(previous: Bool) -> some View {
        let enabled = viewer.position.map { previous ? $0.index > 0 : $0.index + 1 < $0.count } ?? false
        let shortcut = (previous ? MacShortcut.imagePrevious : .imageNext).binding
        return iconButton(previous ? "chevron.left" : "chevron.right",
                          help: L10n.string(previous ? "Previous file" : "Next file"), shortcut: shortcut) {
            previous ? viewer.showPrevious() : viewer.showNext()
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .opacity((viewer.position?.count ?? 0) > 1 ? 1 : 0)
    }

    private func iconButton(_ systemName: String, help: String, shortcut: KeyboardShortcut?,
                            action: @escaping () -> Void) -> some View {
        Group {
            if NewDesign.isOn {
                DesignIconButton(systemName: systemName, help: help, shortcut: shortcut, action: action)
            } else {
                ParityIconButton(systemName: systemName, help: help, shortcut: shortcut, action: action)
            }
        }
    }

    @ViewBuilder private func button(_ title: String, prominent: Bool, perform: @escaping () -> Void) -> some View {
        if NewDesign.isOn {
            Button(title, action: perform).designButton(prominent ? .primary : .secondary)
        } else if prominent {
            Button(title, action: perform).buttonStyle(MailPrimaryButtonStyle())
        } else {
            Button(action: perform) { ParityComposerControl(title: title, tint: .primary).fixedSize() }
                .buttonStyle(.plain)
                .parityPointer()
        }
    }
}

struct MailQuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem?.previewItemURL != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.previewItem = nil
        view.close()
    }
}

struct MailAttachmentKeys: NSViewRepresentable {
    let viewer: MailAttachmentViewer

    func makeNSView(context: Context) -> KeyView { KeyView(viewer: viewer) }
    func updateNSView(_ view: KeyView, context: Context) { view.viewer = viewer }

    final class KeyView: NSView {
        var viewer: MailAttachmentViewer
        private var monitor: Any?

        init(viewer: MailAttachmentViewer) {
            self.viewer = viewer
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.take(event) == true } ? nil : event
            }
        }

        private func take(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, !(window.firstResponder is NSText), !MacShortcut.isComposingText,
                  window.attachedSheet == nil else { return false }
            let key = MacShortcutEvent(event)
            switch [MacShortcut.imageClose, .imagePrevious, .imageNext].first(where: { $0.matches(key) }) {
            case .imageClose: viewer.close()
            case .imagePrevious: viewer.showPrevious()
            case .imageNext: viewer.showNext()
            default: return false
            }
            return true
        }
    }
}
