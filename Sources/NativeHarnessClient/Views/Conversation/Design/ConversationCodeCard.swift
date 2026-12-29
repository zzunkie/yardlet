import AppKit
import SwiftUI

struct ConversationCodeCard: Equatable {
    let fill: ThemeRGB
    let label: ThemeRGB
    let line: ThemeRGB

    init?(skin: DesignSkin?) {
        guard let skin else { return nil }
        fill = skin.card.over(skin.palette.main)
        label = skin.text2.over(fill)
        line = skin.line.over(fill)
    }

    func draw(in context: CGContext, box: CGRect, language: String, isTruncated: Bool) {
        let radius = ParityRadius.surface
        let path = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.addPath(path)
        context.setFillColor(fill.nsColor.cgColor)
        context.fillPath()
        if isTruncated {
            context.setFillColor(line.nsColor.cgColor)
            context.fill(CGRect(x: box.minX + TranscriptProseMetrics.codePadding,
                                y: box.maxY - TranscriptProseMetrics.codeFooterHeight,
                                width: box.width - 2 * TranscriptProseMetrics.codePadding, height: 1))
        }
        context.restoreGState()
        let title = NSAttributedString(string: language, attributes: [
            .font: NSFont.systemFont(ofSize: ParityType.caption.size),
            .foregroundColor: label.nsColor
        ])
        let size = title.size()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        title.draw(at: CGPoint(x: box.minX + TranscriptProseMetrics.codePadding + 3,
                               y: box.minY + (TranscriptProseMetrics.codeHeaderHeight - size.height) / 2))
        NSGraphicsContext.restoreGraphicsState()
    }
}
