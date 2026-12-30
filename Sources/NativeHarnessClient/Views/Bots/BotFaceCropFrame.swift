import AppKit
import SwiftUI

struct BotFaceCropFrame: View {
    let image: CGImage
    @Binding var crop: BotFaceCrop
    var side: CGFloat = 132

    @State private var dragStart: BotFaceCrop?
    @State private var zoomStart: BotFaceCrop?

    private var fitted: CGSize {
        let width = CGFloat(image.width), height = CGFloat(image.height), longest = max(width, height, 1)
        return CGSize(width: side * width / longest, height: side * height / longest)
    }

    var body: some View {
        let size = fitted, current = crop.clamped
        let square = current.square(width: image.width, height: image.height)
        let ratio = size.width / CGFloat(max(image.width, 1))
        let frame = CGRect(x: CGFloat(square.x) * ratio, y: CGFloat(square.y) * ratio,
                           width: CGFloat(square.side) * ratio, height: CGFloat(square.side) * ratio)
        ZStack(alignment: .topLeading) {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: size.width, height: size.height)
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addEllipse(in: frame)
            }
            .fill(Color.black.opacity(0.42), style: FillStyle(eoFill: true))
            Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
        }
        .frame(width: size.width, height: size.height)
        .frame(width: side, height: side)
        .background(ParityTheme.well, in: .rect(cornerRadius: 12, style: .continuous))
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .contentShape(.rect)
        .gesture(drag(size))
        .simultaneousGesture(zoom)
        .onScrollWheel { delta in crop = BotFaceCrop(x: crop.x, y: crop.y, size: crop.size - delta / 400).clamped }
        .help(L10n.string("Drag to place the small face. Pinch or scroll to zoom."))
        .accessibilityElement()
        .accessibilityLabel(L10n.string("Small face crop"))
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? -0.05 : 0.05
            crop = BotFaceCrop(x: crop.x, y: crop.y, size: crop.size + step).clamped
        }
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                let start = dragStart ?? crop
                if dragStart == nil { dragStart = crop }
                crop = BotFaceCrop(x: start.x + value.translation.width / max(size.width, 1),
                                   y: start.y + value.translation.height / max(size.height, 1), size: start.size).clamped
            }
            .onEnded { _ in dragStart = nil }
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = zoomStart ?? crop
                if zoomStart == nil { zoomStart = crop }
                crop = BotFaceCrop(x: start.x, y: start.y, size: start.size / max(value.magnification, 0.1)).clamped
            }
            .onEnded { _ in zoomStart = nil }
    }
}

private struct BotScrollWheelReader: NSViewRepresentable {
    let changed: (CGFloat) -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView() }

    func updateNSView(_ view: ReaderView, context: Context) { view.changed = changed }

    final class ReaderView: NSView {
        var changed: ((CGFloat) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
                self.changed?(event.scrollingDeltaY)
                return nil
            }
        }

        override func removeFromSuperview() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            super.removeFromSuperview()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private extension View {
    func onScrollWheel(_ changed: @escaping (CGFloat) -> Void) -> some View {
        background(BotScrollWheelReader(changed: changed))
    }
}
