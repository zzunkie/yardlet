import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A menu item that runs a closure, for AppKit menus built around views that have no responder action of their own.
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

/// What a right-click menu does with a file on disk, the same everywhere a file is shown: its own app, Finder and
/// its path.
@MainActor
enum FileMenuActions {
    static func open(_ url: URL) { NSWorkspace.shared.open(url) }

    static func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    /// A directory link opens in Finder. A package is revealed there without launching it.
    static func openFolderLink(_ url: URL, in workspace: URL) -> Bool {
        guard let folder = WorkspaceFileLocation.folder(url, in: workspace) else { return false }
        if NSWorkspace.shared.isFilePackage(atPath: folder.path(percentEncoded: false)) { reveal(folder) }
        else { open(folder) }
        return true
    }

    static func copyPath(_ url: URL) { TranscriptClipboard.copy(url.path(percentEncoded: false)) }

    /// Opens the file in Preview, falling back to its own app where Preview is missing.
    static func openInPreview(_ url: URL) {
        guard let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") else {
            return open(url)
        }
        NSWorkspace.shared.open([url], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// The right-click menu of an image anywhere in the app: viewing it over the window, copying or saving its bytes,
/// and, for a file on disk, its app, Finder and its path. The bytes are read when a copy or a save asks for them.
struct ImageContextMenu: View {
    let name: String
    let data: @MainActor @Sendable () async -> Data?
    /// The image's file, when it is one on disk.
    var file: URL?
    /// Opens the image over the window (`openImageViewer`); nil where it is already shown that way.
    var view: (() -> Void)?

    init(name: String, file: URL? = nil, view: (() -> Void)? = nil,
         data: @escaping @MainActor @Sendable () async -> Data?) {
        self.name = name
        self.file = file
        self.view = view
        self.data = data
    }

    /// The menu of an image the viewer can show.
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
                ImageViewerModel.save(bytes, name: name, over: NSApp.keyWindow)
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
