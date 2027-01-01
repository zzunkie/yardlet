import Foundation
import UWP
import WinUI

@MainActor
final class FileContentPreview {
    private var lines: FileLinesView?

    func clear() { lines = nil }

    func show(_ file: URL, empty: @escaping @MainActor (String) -> UIElement) async -> UIElement {
        let name = file.lastPathComponent
        let unavailable: @MainActor () -> UIElement = { empty(L10n.string("Preview unavailable for this file")) }
        if let media = WorkspaceFileMedia(file) {
            return switch media.kind {
            case .image: FilePreviews.image(media.url, name: name, unavailable: unavailable)
            case .pdf: PDFPages.view(media.url, name: name, unavailable: empty)
            case .movie, .audio: FilePreviews.film(media.url, name: name, isSound: media.kind == .audio,
                                                   unavailable: unavailable)
            }
        }
        return await words(of: file, links: ConversationLinks()) ?? unavailable()
    }

    func words(of file: URL, links: ConversationLinks) async -> UIElement? {
        let name = file.lastPathComponent, folder = file.deletingLastPathComponent()
        let kind = WorkspaceFilePreviewKind(path: name)
        let read = await Task.detached(priority: .userInitiated) { () -> (WorkspaceFilePreview, WorkspaceFileDocument, FileRows?)? in
            let location = WorkspaceFileLocation(relativePath: name)
            guard let document = try? WorkspaceFileService.read(location, in: folder) else { return nil }
            let preview = kind.map { WorkspaceFilePreview.read(document, as: $0) } ?? .sourceOnly
            guard case .sourceOnly = preview else { return (preview, document, nil) }
            return (preview, document, FileRows(document))
        }.value
        switch read {
        case let (.markdown(markdown), document, _)?:
            return Self.page(FilePreviews.markdown(markdown, name: name, links: links), under: FilePreviews.gaps(in: document))
        case let (.table(table), document, _)?:
            return Self.page(FileTable.make(table, name: name).view, under: FilePreviews.gaps(in: document))
        case let (.sourceOnly, document, rows)?:
            let lines = FileLinesView(document, rows: rows ?? FileRows(document), bookmark: nil) { _ in }
            self.lines = lines
            return Self.page(lines.element, under: document.isPartial ? L10n.string("Large file: only its beginning is shown")
                                 : FilePreviews.gaps(in: document))
        case nil: return nil
        }
    }

    private static func page(_ content: FrameworkElement, under words: String?) -> FrameworkElement {
        guard let words else { return content }
        let page = Grid()
        MailParts.rows(page, [SidebarStyle.auto, SidebarStyle.star])
        page.children.append(PanelBand.make(words))
        try? Grid.setRow(content, 1)
        page.children.append(content)
        return page
    }
}
