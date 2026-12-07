import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum BrowserScreenshotMarks {
    private static let palette: [(red: CGFloat, green: CGFloat, blue: CGFloat)] = [
        (0.90, 0.15, 0.42), (0.12, 0.44, 0.92), (0.07, 0.55, 0.30), (0.80, 0.40, 0.02), (0.50, 0.25, 0.85)
    ]

    static func draw(_ image: Data, format: String, marks: [BrowserAgentMark], cssWidth: Double) -> Data? {
        guard !marks.isEmpty, let source = CGImageSourceCreateWithData(image as CFData, nil),
              let picture = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: format == "jpeg" ? CGImageAlphaInfo.noneSkipLast.rawValue
                                        : CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let width = CGFloat(picture.width), height = CGFloat(picture.height)
        let scale = cssWidth > 0 ? width / CGFloat(cssWidth) : 1
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let line = max(1, (2 * scale).rounded())
        let boxes = marks.map { mark in
            CGRect(x: mark.box.x * scale, y: mark.box.y * scale, width: mark.box.width * scale,
                   height: mark.box.height * scale).integral.intersection(canvas)
        }
        for (index, box) in boxes.enumerated() where !box.isNull && !box.isEmpty {
            let color = Self.color(index)
            context.setFillColor(color.copy(alpha: 0.12) ?? color)
            context.fill(box)
            context.setStrokeColor(color.copy(alpha: 0.95) ?? color)
            context.setLineWidth(line)
            let inset = box.insetBy(dx: line / 2, dy: line / 2)
            context.stroke(!inset.isNull && !inset.isEmpty ? inset : box)
        }
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 11 * scale, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, 11 * scale, nil)
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        for (index, box) in boxes.enumerated() where !box.isNull && !box.isEmpty {
            let text = NSAttributedString(string: marks[index].label, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): white
            ])
            let label = CTLineCreateWithAttributedString(text)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let textWidth = CGFloat(CTLineGetTypographicBounds(label, &ascent, &descent, &leading))
            let pad = 3 * scale
            let size = CGSize(width: (textWidth + 2 * pad).rounded(.up), height: (ascent + descent + pad).rounded(.up))
            var origin = CGPoint(x: box.minX, y: box.minY - size.height)
            if origin.y < 0 { origin.y = box.minY }
            origin.x = min(max(0, origin.x), max(0, width - size.width))
            origin.y = min(max(0, origin.y), max(0, height - size.height))
            let badge = CGRect(origin: origin, size: size)
            let color = Self.color(index)
            let corner = max(0, min(3 * scale, badge.width / 2, badge.height / 2))
            context.addPath(CGPath(roundedRect: badge, cornerWidth: corner, cornerHeight: corner, transform: nil))
            context.setFillColor(color)
            context.fillPath()
            context.saveGState()
            context.textMatrix = .identity
            context.translateBy(x: badge.minX + pad, y: badge.maxY - pad / 2 - descent)
            context.scaleBy(x: 1, y: -1)
            CTLineDraw(label, context)
            context.restoreGState()
        }
        guard let marked = context.makeImage() else { return nil }
        let output = NSMutableData()
        let type = (format == "jpeg" ? UTType.jpeg : UTType.png).identifier as CFString
        guard let destination = CGImageDestinationCreateWithData(output, type, 1, nil) else { return nil }
        let options = format == "jpeg" ? [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary : nil
        CGImageDestinationAddImage(destination, marked, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    private static func color(_ index: Int) -> CGColor {
        let tone = palette[index % palette.count]
        return CGColor(srgbRed: tone.red, green: tone.green, blue: tone.blue, alpha: 1)
    }
}
