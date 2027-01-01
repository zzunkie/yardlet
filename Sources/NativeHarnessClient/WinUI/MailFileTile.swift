import Foundation
import UWP
import WinUI

@MainActor
enum MailFileTile {
    private static let width = 156.0
    private static let height = 108.0
    private static let sharpness = 2.0

    static func make(_ file: MailAttachment, picture: URL?, name: TextBlock, size: TextBlock) -> FrameworkElement {
        let frame = Border()
        frame.width = width
        frame.height = height
        frame.horizontalAlignment = .left
        frame.cornerRadius = ComposerParts.corners(8)
        frame.background = (MailLook.current.isDesign ? WindowsTheme.selectedFill : WindowsTheme.subtleFill).brush
        let sign = ComposerParts.glyph(MailParts.Glyph.attachment, size: 24)
        sign.horizontalAlignment = .center
        frame.child = sign
        if let picture { draw(picture, in: frame) }
        let words = Grid()
        words.maxWidth = width
        words.horizontalAlignment = .left
        words.columnSpacing = 6
        SidebarStyle.columns(words, [SidebarStyle.star, SidebarStyle.auto])
        words.children.append(name)
        try? Grid.setColumn(size, 1)
        words.children.append(size)
        return ConnectorSetupParts.column(spacing: 4, [frame, words])
    }

    private static func draw(_ picture: URL, in frame: Border) {
        let isPDF = WorkspaceFileMedia(picture)?.kind == .pdf
        Task {
            let drawn = isPDF ? await PDFPages.firstPage(of: picture, width: width * sharpness, height: height * sharpness)
                : await PackagedImage.picture(of: picture, width: Int32(width * sharpness), height: Int32(height * sharpness))
            guard let drawn else { return }
            let image = Image()
            image.source = drawn
            image.stretch = isPDF ? .uniform : .uniformToFill
            frame.child = image
        }
    }
}
