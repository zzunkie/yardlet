import AppKit
import Quartz
import SwiftUI

struct PersonalAgentAttachmentPreview: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let file: PersonalAgentPreviewFile
    let close: () -> Void
    @State private var saveFailed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(file.url.lastPathComponent).lineLimit(1)
                Spacer()
                Button(L10n.string("Save…")) {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = file.url.lastPathComponent
                    if panel.runModal() == .OK, let destination = panel.url {
                        do { try Data(contentsOf: file.url).write(to: destination, options: .atomic) }
                        catch { saveFailed = true }
                    }
                }
                Button(L10n.string("Done"), action: close).keyboardShortcut(MacShortcut.dismiss.binding)
            }
            .padding(16)
            .fixedSize(horizontal: false, vertical: true)
            .background(ParityTheme.canvas)
            if saveFailed { Text(L10n.string("The attachment could not be saved.")).font(.yardlet(.caption, scale: interfaceScale)).padding(8) }
            NativeAttachmentPreview(url: file.url).frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
        }
        .frame(minWidth: 620, minHeight: 460)
        .background(ParityTheme.canvas)
    }
}

private struct NativeAttachmentPreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.shouldCloseWithWindow = false
        view.autostarts = false
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem?.previewItemURL != url { view.previewItem = url as NSURL }
    }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}
