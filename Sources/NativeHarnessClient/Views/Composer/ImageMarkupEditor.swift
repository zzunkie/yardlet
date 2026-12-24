import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

extension ImageMarkupModel {
    convenience init(image: CGImage) {
        self.init(size: CGSize(width: image.width, height: image.height))
    }
}

extension ImageMarkupModel.Tool {
    var symbol: String {
        switch self {
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .pen: "scribble"
        }
    }
}

enum ImageMarkupRenderer {
    static func draw(_ marks: [ImageMark], in context: CGContext) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for mark in marks {
            let (red, green, blue) = mark.color.components
            context.setStrokeColor(red: red, green: green, blue: blue, alpha: 1)
            context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
            context.setLineWidth(mark.lineWidth)
            let outline = mark.outline
            guard let first = outline.line.first else { continue }
            context.move(to: first)
            outline.line.dropFirst().forEach { context.addLine(to: $0) }
            if outline.isClosed { context.closePath() }
            context.strokePath()
            guard let tip = outline.head.first else { continue }
            context.move(to: tip)
            outline.head.dropFirst().forEach { context.addLine(to: $0) }
            context.closePath()
            context.fillPath()
        }
    }

    static func png(_ image: CGImage, marks: [ImageMark]) -> Data? {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw(marks, in: context)
        guard let marked = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, marked, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func image(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height)
        ] as CFDictionary)
    }

    static func saveCopy(_ image: CGImage, marks: [ImageMark]) -> URL? {
        guard let data = png(image, marks: marks) else { return nil }
        return try? ComposerAttachmentIntake.storePastedImage(data, fileExtension: "png")
    }
}

@MainActor
enum ImageMarkupPresenter {
    static var open: @MainActor (_ image: URL, _ window: NSWindow?, _ saved: @escaping (URL) -> Void) -> Void = presentSheet

    private static func presentSheet(_ url: URL, over window: NSWindow?, saved: @escaping (URL) -> Void) {
        guard let window = window ?? NSApp.keyWindow, let image = ImageMarkupRenderer.image(at: url) else {
            NSSound.beep()
            return
        }
        let sheet = NSWindow(contentRect: NSRect(origin: .zero, size: ImageMarkupEditor.windowSize(for: image)),
                             styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        let model = ImageMarkupModel(image: image)
        var isSaving = false
        sheet.contentViewController = NSHostingController(rootView: ImageMarkupEditor(image: image, model: model) { result in
            guard sheet.sheetParent != nil, !isSaving else { return }
            guard let marks = result, !marks.isEmpty else { return window.endSheet(sheet) }
            isSaving = true
            Task {
                let copy = await Task.detached(priority: .userInitiated) { ImageMarkupRenderer.saveCopy(image, marks: marks) }.value
                window.endSheet(sheet)
                if let copy { saved(copy) } else { NSSound.beep() }
            }
        })
        window.beginSheet(sheet)
    }
}

struct ImageMarkupEditor: View {
    let image: CGImage
    let model: ImageMarkupModel
    let finish: ([ImageMark]?) -> Void

    @State private var dragStart: CGPoint?

    static func windowSize(for image: CGImage) -> NSSize {
        let scale = min(1, 880 / CGFloat(image.width), 620 / CGFloat(image.height))
        return NSSize(width: max(480, CGFloat(image.width) * scale + 32), height: max(320, CGFloat(image.height) * scale + 84))
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            GeometryReader { proxy in
                let fit = min(proxy.size.width / model.size.width, proxy.size.height / model.size.height, 1)
                let shown = CGSize(width: model.size.width * fit, height: model.size.height * fit)
                canvas(scale: fit)
                    .frame(width: shown.width, height: shown.height)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { value in
                            let start = CGPoint(x: value.startLocation.x / fit, y: value.startLocation.y / fit)
                            model.drag(from: start, to: CGPoint(x: value.location.x / fit, y: value.location.y / fit))
                        }
                        .onEnded { _ in model.endDrag() })
                    .accessibilityElement()
                    .accessibilityLabel(L10n.string("Image to mark up"))
                    .accessibilityAddTraits(.isImage)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(16)
        }
        .background(ParityTheme.canvas)
    }

    private func canvas(scale: CGFloat) -> some View {
        Canvas { context, size in
            context.draw(Image(decorative: image, scale: 1), in: CGRect(origin: .zero, size: size))
            context.withCGContext { cg in
                cg.scaleBy(x: scale, y: scale)
                ImageMarkupRenderer.draw(model.marks + (model.drawing.map { [$0] } ?? []), in: cg)
            }
        }
        .overlay { Rectangle().stroke(ParityTheme.separator) }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker(L10n.string("Tool"), selection: Binding(get: { model.tool }, set: { model.tool = $0 })) {
                ForEach(ImageMarkupModel.Tool.allCases, id: \.self) { tool in
                    Image(systemName: tool.symbol).help(tool.name).accessibilityLabel(tool.name).tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            HStack(spacing: 6) {
                ForEach(ImageMark.Color.allCases, id: \.self) { color in
                    Button { model.color = color } label: {
                        Circle()
                            .fill(SwiftUI.Color(red: color.components.red, green: color.components.green, blue: color.components.blue))
                            .frame(width: 16, height: 16)
                            .overlay { Circle().stroke(Color.primary.opacity(model.color == color ? 0.9 : 0.15),
                                                       lineWidth: model.color == color ? 2 : 1) }
                            .padding(2)
                    }
                    .buttonStyle(.plain)
                    .parityPointer()
                    .help(color.name)
                    .accessibilityLabel(color.name)
                    .accessibilityAddTraits(model.color == color ? .isSelected : [])
                }
            }
            ParityIconButton(systemName: "arrow.uturn.backward", help: L10n.string("Undo")) { model.undo() }
                .keyboardShortcut(MacShortcut.markupUndo.binding)
                .disabled(model.marks.isEmpty)
            Spacer(minLength: 8)
            Button(L10n.string("Cancel")) { finish(nil) }
                .keyboardShortcut(MacShortcut.dismiss.binding)
            Button(L10n.string("Done")) { finish(model.marks) }
                .keyboardShortcut(MacShortcut.confirmDialog.binding)
                .parityProminentButton()
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .frame(height: 44)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
    }
}
