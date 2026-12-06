import AppKit
import AVKit
import ImageIO
import PDFKit
import SwiftUI

struct WorkspaceFileMediaView: View {
    let media: WorkspaceFileMedia

    var body: some View {
        switch media.kind {
        case .image: FileImageView(url: media.url)
        case .pdf: FilePDFView(url: media.url)
        case .movie, .audio: FilePlayerView(url: media.url, audioOnly: media.kind == .audio)
        }
    }
}

private struct FileImageView: View {
    let url: URL
    @State private var image: DecodedImage?
    @State private var isUnavailable = false
    @Environment(\.openImageViewer) private var openImageViewer

    private var item: ImageViewerItem { ImageViewerItem(name: url.lastPathComponent, source: .url(url)) }

    var body: some View {
        Group {
            if let image {
                Image(decorative: image.cgImage, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { openImageViewer(ImageViewerRequest(items: [item], index: 0)) }
                    .contextMenu {
                        ImageContextMenu(item) { openImageViewer(ImageViewerRequest(items: [item], index: 0)) }
                    }
                    .parityPointer()
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusable()
                    .focusEffectDisabled()
                    .onCopyCommand { [NSItemProvider(contentsOf: url)].compactMap { $0 } }
                    .accessibilityElement()
                    .accessibilityLabel(url.lastPathComponent)
                    .accessibilityAddTraits([.isImage, .isButton])
            } else if isUnavailable {
                WorkSurfaceEmptyState(title: L10n.string("Preview unavailable for this file"), systemName: "photo")
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: url) {
            image = nil
            isUnavailable = false
            let url = url
            let decoder = ImageFrameDecoder(url: url)
            var index = 0
            while !Task.isCancelled {
                let frame = await decoder.frame(index)
                guard !Task.isCancelled else { return }
                image = frame
                isUnavailable = frame == nil
                guard let frame, frame.frameCount > 1 else { return }
                do { try await Task.sleep(for: .seconds(frame.duration)) } catch { return }
                index = (index + 1) % frame.frameCount
            }
        }
    }
}

struct DecodedImage: @unchecked Sendable {
    static let longSidePixels = 4_096
    let cgImage: CGImage
    let size: CGSize

    let frameCount: Int
    let duration: Double

    init?(source: CGImageSource, index: Int) {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              var height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0 else { return nil }
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation >= 5 { swap(&width, &height) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(Int(max(width, height)), Self.longSidePixels)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
        let dpi = (properties[kCGImagePropertyDPIWidth] as? CGFloat).flatMap { $0 > 0 ? $0 : nil } ?? 72
        let animation = [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary, kCGImagePropertyHEICSDictionary]
            .compactMap { properties[$0] as? [CFString: Any] }.first
        frameCount = animation == nil ? 1 : CGImageSourceGetCount(source)
        let delay = animation?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
            ?? animation?[kCGImagePropertyGIFDelayTime] as? Double
            ?? animation?[kCGImagePropertyAPNGUnclampedDelayTime] as? Double
            ?? animation?[kCGImagePropertyAPNGDelayTime] as? Double
            ?? animation?[kCGImagePropertyHEICSDelayTime] as? Double ?? 0.1
        duration = max(0.02, delay)
        cgImage = image
        size = CGSize(width: width * 72 / dpi, height: height * 72 / dpi)
    }
}

private struct FilePDFView: View {
    let url: URL
    @State private var isInShownWindow: Bool?
    @State private var isUnavailable = false

    var body: some View {
        Group {
            if isUnavailable {
                WorkSurfaceEmptyState(title: L10n.string("Preview unavailable for this file"), systemName: "doc.richtext")
            } else {
                switch isInShownWindow {
                case true?: FilePDFKitView(url: url, onUnavailable: { isUnavailable = true })
                case false?: FilePDFPages(url: url)
                        .contextMenu { FilePDFMenu(url: url) }
                case nil: Color.clear
                }
            }
        }
        .background(ShownWindowReader { isInShownWindow = $0 })
        .onChange(of: url) { isUnavailable = false }
    }
}

private struct FilePDFMenu: View {
    let url: URL

    var body: some View {
        Button(L10n.string("Open in Preview")) { FileMenuActions.openInPreview(url) }
        Button(L10n.string("Show in Finder")) { FileMenuActions.reveal(url) }
        Button(L10n.string("Copy path")) { FileMenuActions.copyPath(url) }
    }
}

private struct ShownWindowReader: NSViewRepresentable {
    let report: @MainActor (Bool) -> Void

    final class Probe: NSView {
        var report: (@MainActor (Bool) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else { return }
            let isShown = window.isVisible
            DispatchQueue.main.async { [weak self] in self?.report?(isShown) }
            guard !isShown else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, window.isVisible else { return }
                    self.stopObserving()
                    self.report?(true)
                }
            }
        }

        func stopObserving() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.report = report
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) { probe.report = report }

    static func dismantleNSView(_ probe: Probe, coordinator: ()) {
        probe.stopObserving()
        probe.report = nil
    }
}

private struct FilePDFKitView: NSViewRepresentable {
    let url: URL
    let onUnavailable: @MainActor () -> Void

    func makeNSView(context: Context) -> FilePDFKitPDFView {
        let view = FilePDFKitPDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = .clear
        load(into: view)
        return view
    }

    func updateNSView(_ view: FilePDFKitPDFView, context: Context) {
        if view.fileURL != url { load(into: view) }
    }

    private func load(into view: FilePDFKitPDFView) {
        view.fileURL = url
        view.setAccessibilityLabel(url.lastPathComponent)
        view.document = nil
        let url = url, onUnavailable = onUnavailable
        Task { [weak view] in
            let read = await Task.detached(priority: .userInitiated) { ReadPDF(document: PDFDocument(url: url)) }.value
            guard let view, view.fileURL == url else { return }
            if let document = read.document, document.pageCount > 0 { view.document = document } else { onUnavailable() }
        }
    }
}

private struct ReadPDF: @unchecked Sendable {
    let document: PDFDocument?
}

final class FilePDFKitPDFView: PDFView {
    var fileURL: URL?

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let fileURL else { return menu }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(ActionMenuItem(L10n.string("Open in Preview")) { FileMenuActions.openInPreview(fileURL) })
        menu.addItem(ActionMenuItem(L10n.string("Show in Finder")) { FileMenuActions.reveal(fileURL) })
        menu.addItem(ActionMenuItem(L10n.string("Copy path")) { FileMenuActions.copyPath(fileURL) })
        return menu
    }
}

private struct FilePDFPages: View {
    let url: URL
    @State private var pages: PDFPages?
    @State private var isUnavailable = false

    var body: some View {
        Group {
            if let pages {
                GeometryReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(pages.sizes.indices, id: \.self) { index in
                                if let size = pages.sizes[index] {
                                    PDFPageImage(renderer: pages.renderer, index: index, size: size,
                                                 width: max(1, proxy.size.width - 32))
                                }
                            }
                        }
                        .padding(16)
                    }
                }
                .accessibilityLabel(url.lastPathComponent)
            } else if isUnavailable {
                WorkSurfaceEmptyState(title: L10n.string("Preview unavailable for this file"), systemName: "doc.richtext")
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: url) {
            close()
            isUnavailable = false
            let renderer = PDFPageRenderer(url: url)
            let sizes = await renderer.open()
            guard !Task.isCancelled, !sizes.isEmpty else {
                isUnavailable = !Task.isCancelled
                return await renderer.close()
            }
            pages = PDFPages(renderer: renderer, sizes: sizes)
        }
        .onDisappear { close() }
    }

    private func close() {
        guard let renderer = pages?.renderer else { return }
        pages = nil
        Task { await renderer.close() }
    }
}

private struct PDFPages {
    let renderer: PDFPageRenderer
    let sizes: [CGSize?]
}

private struct PDFPageImage: View {
    let renderer: PDFPageRenderer
    let index: Int
    let size: CGSize
    let width: CGFloat
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?

    var body: some View {
        let height = width * size.height / max(1, size.width)
        let pixels = CGSize(width: (width * displayScale).rounded(), height: (height * displayScale).rounded())
        Group {
            if let image {
                Image(decorative: image, scale: displayScale).resizable()
            } else {
                Color.white
            }
        }
        .frame(width: width, height: height)
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
        .task(id: pixels) {
            if let drawn = await renderer.image(of: index, pixels: pixels), !Task.isCancelled { image = drawn }
        }
        .onDisappear { image = nil }
    }
}

actor PDFPageRenderer {
    private let url: URL
    private var document: PDFDocument?
    init(url: URL) { self.url = url }

    func open() -> [CGSize?] {
        autoreleasepool {
            guard let document = PDFDocument(url: url) else { return [] }
            self.document = document
            return (0..<document.pageCount).map { index in
                document.page(at: index).map { page in
                    let bounds = page.bounds(for: .cropBox)
                    return page.rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
                }
            }
        }
    }

    func image(of index: Int, pixels: CGSize) -> CGImage? {
        guard !Task.isCancelled, let page = document?.page(at: index) else { return nil }
        return autoreleasepool {
            var rect = CGRect(origin: .zero, size: pixels)
            return page.thumbnail(of: pixels, for: .cropBox).cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
    }

    func close() {
        autoreleasepool { document = nil }
    }
}

actor ImageFrameDecoder {
    private let url: URL
    private var source: CGImageSource?
    init(url: URL) { self.url = url }

    func frame(_ index: Int) -> DecodedImage? {
        if source == nil {
            source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        }
        guard let source else { return nil }
        return autoreleasepool {
            defer { CGImageSourceRemoveCacheAtIndex(source, index) }
            return DecodedImage(source: source, index: index)
        }
    }
}

private struct FilePlayerView: View {
    let url: URL
    let audioOnly: Bool
    @State private var player: AVPlayer?
    @State private var size = CGSize(width: 640, height: 360)
    @State private var unavailable = false

    var body: some View {
        Group {
            if unavailable {
                WorkSurfaceEmptyState(title: L10n.string("Preview unavailable for this file"), systemName: "play.slash") {
                    FileElsewhereButtons(url: url).controlSize(.small)
                }
            } else if let player {
                GeometryReader { proxy in
                    let scale = min(1, max(1, proxy.size.width - 32) / max(1, size.width), max(1, proxy.size.height - 32) / max(1, size.height))
                    let width = audioOnly ? min(640, max(1, proxy.size.width - 32)) : size.width * scale
                    NativeFilePlayer(player: player, audioOnly: audioOnly, onFailure: { unavailable = true; stop() })
                        .frame(width: width, height: audioOnly ? 160 : width * size.height / max(1, size.width))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: url) {
            stop()
            unavailable = false
            let asset = AVURLAsset(url: url)
            do {
                guard try await asset.load(.isPlayable) else { unavailable = true; return }
                if !audioOnly, let track = try await asset.loadTracks(withMediaType: .video).first {
                    let dimensions = try await track.load(.naturalSize)
                    let transform = try await track.load(.preferredTransform)
                    let rect = CGRect(origin: .zero, size: dimensions).applying(transform)
                    size = CGSize(width: abs(rect.width), height: abs(rect.height))
                }
                guard !Task.isCancelled else { return }
                player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
        .onDisappear { stop() }
    }

    private func stop() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}

struct NativeFilePlayer: NSViewRepresentable {
    let player: AVPlayer
    let audioOnly: Bool
    var allowsFullScreen = false
    var onFailure: () -> Void = {}
    final class Coordinator {
        var observation: NSKeyValueObservation?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = allowsFullScreen && !audioOnly
        view.allowsPictureInPicturePlayback = allowsFullScreen && !audioOnly
        view.updatesNowPlayingInfoCenter = false
        view.player = player
        context.coordinator.observation = player.currentItem?.observe(\.status, options: [.initial, .new]) { item, _ in
            if item.status == .failed {
                Task { @MainActor in onFailure() }
            }
        }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.observation = nil
        view.player?.pause()
        view.player?.replaceCurrentItem(with: nil)
        view.player = nil
    }
}
