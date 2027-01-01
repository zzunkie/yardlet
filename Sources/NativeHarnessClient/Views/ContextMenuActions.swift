import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ActionMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, action run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func runAction() { run() }
}

@MainActor
enum FileMenuActions {
    static func open(_ url: URL) { NSWorkspace.shared.open(url) }

    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    static func openFolderLink(_ url: URL, in workspace: URL) -> Bool {
        guard let folder = WorkspaceFileLocation.folder(url, in: workspace) else { return false }
        if NSWorkspace.shared.isFilePackage(atPath: folder.path(percentEncoded: false)) { reveal(folder) }
        else { open(folder) }
        return true
    }

    static func copyPath(_ url: URL) { TranscriptClipboard.copy(PathRules.written(url.path(percentEncoded: false))) }

    static func openInPreview(_ url: URL) {
        guard let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") else {
            return open(url)
        }
        NSWorkspace.shared.open([url], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
    }
}

struct ImageContextMenu: View {
    let name: String
    let data: @MainActor @Sendable () async -> Data?
    var file: URL?
    var view: (() -> Void)?

    init(name: String, file: URL? = nil, view: (() -> Void)? = nil,
         data: @escaping @MainActor @Sendable () async -> Data?) {
        self.name = name
        self.file = file
        self.view = view
        self.data = data
    }

    init(_ item: ImageViewerItem, view: (() -> Void)? = nil) {
        var file: URL?
        if case let .url(url) = item.source, url.isFileURL { file = url }
        self.init(name: item.name, file: file, view: view) { await item.originalData() }
    }

    var body: some View {
        if let view {
            Button(L10n.string("View the image"), action: view)
        }
        Button(L10n.string("Copy Image")) {
            Task { @MainActor in
                guard let bytes = await data() else { return NSSound.beep() }
                ImageViewerModel.copy(bytes)
            }
        }
        Button(L10n.string("Save Image…")) {
            Task { @MainActor in
                guard let bytes = await data() else { return NSSound.beep() }
                ImageViewerModel.save(bytes, name: name, source: file, over: NSApp.keyWindow)
            }
        }
        if let file {
            Divider()
            Button(L10n.string("Open in its app")) { FileMenuActions.open(file) }
            Button(L10n.string("Show in Finder")) { FileMenuActions.reveal(file) }
            Button(L10n.string("Copy path")) { FileMenuActions.copyPath(file) }
        }
    }
}
