import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class AgentFileDialog {
    private let file: PersonalAgentPreviewFile
    private let windowHandle: @MainActor () -> UInt64
    private let dialog = ContentDialog()
    private let slot = Border()
    private let problem = ConnectorSetupParts.problem()
    private let content = FileContentPreview()
    private var isSaving = false

    static func open(_ file: PersonalAgentPreviewFile, over owner: FrameworkElement,
                     windowHandle: @escaping @MainActor () -> UInt64) async {
        guard let root = owner.xamlRoot else { return }
        let viewer = AgentFileDialog(file, windowHandle: windowHandle)
        await viewer.show(over: owner, root: root)
    }

    private init(_ file: PersonalAgentPreviewFile, windowHandle: @escaping @MainActor () -> UInt64) {
        self.file = file
        self.windowHandle = windowHandle
    }

    private func show(over owner: FrameworkElement, root: XamlRoot) async {
        let width = min(900, max(320, Double(root.size.width) - 160))
        let height = min(640, max(240, Double(root.size.height) - 240))
        for name in ["ContentDialogMaxWidth", "ContentDialogMaxHeight"] { _ = dialog.resources?.insert(name, 100_000.0) }
        slot.width = width
        slot.height = height
        dialog.title = file.url.lastPathComponent
        dialog.content = ConnectorSetupParts.column(spacing: 8, [problem, slot])
        dialog.primaryButtonText = L10n.string("Save…")
        dialog.closeButtonText = L10n.string("Done")
        dialog.defaultButton = .close
        dialog.place(over: root)
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            Task { await self?.save() }
        }
        slot.child = SidePanelParts.loading(L10n.string("Loading…"))
        let reading = Task { [weak self] in
            guard let self else { return }
            self.slot.child = await self.preview(of: self.file.url)
        }
        _ = try? await dialog.showAsync()?.get()
        reading.cancel()
        slot.child = nil
        content.clear()
    }

    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        let source = file.url
        guard let place = await WindowsFolderPicker.chooseSavePlace(window: windowHandle(), title: L10n.string("Save"),
                                                                    name: source.lastPathComponent) else { return }
        do {
            try await Task.detached(priority: .userInitiated) {
                try KeptFile.replace(place, with: Data(contentsOf: source))
                DownloadMark.set(on: place)
            }.value
            ConnectorSetupParts.show(nil, in: problem)
        } catch {
            ConnectorSetupParts.show(L10n.string("The attachment could not be saved."), in: problem)
        }
    }

    private func preview(of file: URL) async -> UIElement {
        await content.show(file) {
            SidePanelParts.emptyState(title: $0, detail: L10n.string("Save the file to open it in its own app."),
                                      glyph: RailCards.glyph(file))
        }
    }
}
