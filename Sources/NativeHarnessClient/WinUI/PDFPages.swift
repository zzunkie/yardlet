import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

struct PDFPagePlaces {
    static let margin = 16.0
    static let spacing = 12.0
    static let longestDrawn = 8_192.0

    let tops: [Double]
    let heights: [Double]

    init(aspects: [Double], width: Double) {
        var tops: [Double] = [], heights: [Double] = [], top = Self.margin
        for aspect in aspects {
            let height = (width * aspect).rounded()
            tops.append(top)
            heights.append(height)
            top += height + Self.spacing
        }
        self.tops = tops
        self.heights = heights
    }

    static func drawnWidth(_ pixels: UInt32, aspect: Double) -> UInt32 {
        UInt32(max(1, min(Double(pixels), (longestDrawn / max(aspect, 0.01)).rounded())))
    }

    static func widthInside(width: Double, height: Double, aspect: Double) -> UInt32 {
        drawnWidth(UInt32(max(1, min(width, (height / max(aspect, 0.01)).rounded()))), aspect: aspect)
    }

    static func filled(_ aspects: [Double?]) -> [Double]? {
        guard var last = aspects.lazy.compactMap(\.self).first else { return nil }
        return aspects.map {
            last = $0 ?? last
            return last
        }
    }

    func shown(from offset: Double, height: Double, beside: Int = 1) -> Range<Int> {
        guard !tops.isEmpty else { return 0..<0 }
        let first = tops.indices.first { tops[$0] + heights[$0] > offset } ?? tops.count - 1
        let end = tops.indices.last { tops[$0] < offset + height } ?? first
        return max(0, first - beside)..<min(tops.count, max(first, end) + beside + 1)
    }
}

@MainActor
final class PDFPages {
    private struct Drawn: Equatable {
        let page: Int
        let width: UInt32
    }

    private nonisolated static let mostKeptInMemory = 64 * 1024 * 1024

    private let document: PdfDocument
    private let aspects: [Double]
    private let pages: [Border]
    private var places: PDFPagePlaces
    private var width = 0.0
    private var scale = 1.0
    private var drawn: [Int: UInt32] = [:]
    private var wanted: [Drawn] = []
    private var isDrawing = false
    private var seen = (offset: 0.0, height: 0.0)
    private var scaleWatch: (root: XamlRoot, watch: EventCleanup)?

    static func view(_ url: URL, name: String, home: FilePreviews.Home = .thisPC,
                     openPage: (@MainActor (URL) -> Void)? = nil,
                     ready: @escaping @MainActor (WinUI.Control) -> Void = { _ in },
                     unavailable: @escaping @MainActor (String) -> UIElement) -> UIElement {
        let place = Border(), opening = Opening()
        place.child = FilePreviews.loading()
        place.loaded.addHandler { sender, _ in
            guard let place = sender as? Border else { return }
            opening.start {
                do {
                    let pages = try await open(url)
                    try Task.checkCancellation()
                    let scroller = pages.scroller(name: name)
                    SidePanelParts.offerMenu(on: scroller) { FilePreviews.menu(for: url, home: home, openPage: openPage) }
                    place.child = scroller
                    ready(scroller)
                    QAEventLog.shared.write("files pdf: \(pages.aspects.count) pages")
                } catch {
                    guard !Task.isCancelled else { return }
                    QAEventLog.shared.write("files pdf: not opened: \(QAEventLog.masked(error))")
                    place.child = unavailable(words(for: error))
                }
            }
        }
        place.onLeavingPage { opening.stop() }
        return place
    }

    @MainActor
    private final class Opening {
        private var task: Task<Void, Never>?
        private var isDone = false

        func start(_ work: @escaping @MainActor () async -> Void) {
            guard task == nil, !isDone else { return }
            task = Task {
                await work()
                if !Task.isCancelled { isDone = true }
            }
        }

        func stop() {
            guard !isDone else { return }
            task?.cancel()
            task = nil
        }
    }

    private static func words(for error: any Swift.Error) -> String {
        let isLocked = (error as? WindowsFoundation.Error)?.hr == Int32(bitPattern: 0x8007_052B)
        return L10n.string(isLocked ? "This PDF has a password" : "Preview unavailable for this file")
    }

    static func firstPage(of url: URL, width: Double, height: Double) async -> BitmapImage? {
        do {
            let document = try await document(url)
            return try await bitmap(of: 0, in: document) { PDFPagePlaces.widthInside(width: width, height: height, aspect: $0) }
        } catch {
            QAEventLog.shared.write("files pdf: no first page: \(QAEventLog.masked(error))")
            return nil
        }
    }

    private static func bitmap(of index: Int, in document: PdfDocument, width: (Double) -> UInt32) async throws -> BitmapImage? {
        guard index < Int(document.pageCount), let page = try document.getPage(UInt32(index)) else { return nil }
        defer { try? page.close() }
        let options = PdfPageRenderOptions()
        options.destinationWidth = width(page.size.width > 0 ? Double(page.size.height / page.size.width) : 1)
        let stream = WindowsComponents.memoryStream()
        try await page.renderToStreamAsync(stream, options)?.get()
        try stream.seek(0)
        let bitmap = BitmapImage()
        try await bitmap.setSourceAsync(stream)?.get()
        return bitmap
    }

    private static func open(_ url: URL) async throws -> PDFPages {
        nonisolated(unsafe) let document = try await document(url)
        try Task.checkCancellation()
        guard let aspects = PDFPagePlaces.filled(try await aspects(of: document)) else { throw WorkspaceFileError.unsupported }
        return PDFPages(document, aspects: aspects)
    }

    @concurrent private nonisolated static func aspects(of document: PdfDocument) async throws -> [Double?] {
        try (0..<document.pageCount).map { index in
            try Task.checkCancellation()
            guard let page = try? document.getPage(index) else { return nil }
            defer { try? page.close() }
            return page.size.width > 0 ? Double(page.size.height / page.size.width) : nil
        }
    }

    private static func document(_ url: URL) async throws -> PdfDocument {
        let document: PdfDocument?
        if let data = await bytes(of: url), let stream = try? await WindowsStreams.stream(data) {
            document = try await PdfDocument.loadFromStreamAsync(stream)?.get()
        } else {
            let file = try await StorageFile.getFileFromPathAsync(url.nativePath)?.get()
            document = try await PdfDocument.loadFromFileAsync(file)?.get()
        }
        guard let document else { throw WorkspaceFileError.unsupported }
        return document
    }

    @concurrent private nonisolated static func bytes(of url: URL) async -> Data? {
        guard let size = (try? url.fileValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0, size <= mostKeptInMemory
        else { return nil }
        return try? Data(contentsOf: url)
    }

    private init(_ document: PdfDocument, aspects: [Double]) {
        self.document = document
        self.aspects = aspects
        places = PDFPagePlaces(aspects: aspects, width: 0)
        pages = aspects.map { _ in
            let page = Border()
            page.background = WindowsTheme.subtleFill.brush
            page.horizontalAlignment = .center
            return page
        }
    }

    private func scroller(name: String) -> ScrollViewer {
        let stack = StackPanel()
        stack.spacing = PDFPagePlaces.spacing
        let margin = PDFPagePlaces.margin
        stack.padding = Thickness(left: margin, top: margin, right: margin, bottom: margin)
        stack.background = ConversationStyle.clear.brush
        for page in pages { stack.children.append(page) }
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.isTabStop = true
        scroller.content = stack
        try? AutomationProperties.setName(scroller, name)
        scroller.sizeChanged.addHandler { sender, _ in
            if let scroller = sender as? ScrollViewer { self.fit(scroller) }
        }
        scroller.loaded.addHandler { sender, _ in
            guard let scroller = sender as? ScrollViewer else { return }
            self.followScale(of: scroller.xamlRoot)
            if scroller.viewportWidth > 0 { self.fit(scroller) }
        }
        scroller.unloaded.addHandler { sender, _ in
            guard let scroller = sender as? ScrollViewer, !scroller.isLoaded else { return }
            self.followScale(of: nil)
            self.wanted = []
        }
        scroller.viewChanged.addHandler { sender, _ in
            if let scroller = sender as? ScrollViewer { self.look(at: scroller) }
        }
        return scroller
    }

    private func followScale(of root: XamlRoot?) {
        scaleWatch?.watch.dispose()
        scaleWatch = nil
        guard let root else { return }
        let watch = root.changed.addHandler { [weak self] root, _ in
            guard let self, let root, width > 0 else { return }
            let scale = DisplayScale.atLeastOne(Double(root.rasterizationScale))
            guard scale != self.scale else { return }
            self.scale = scale
            look()
        }
        scaleWatch = (root, watch)
    }

    private func fit(_ scroller: ScrollViewer) {
        fit(Double(scroller.viewportWidth), scale: DisplayScale.atLeastOne(Double(scroller.xamlRoot?.rasterizationScale ?? 1)))
        look(at: scroller)
    }

    private func fit(_ viewport: Double, scale: Double) {
        let width = max(80, viewport - 2 * PDFPagePlaces.margin).rounded()
        guard width != self.width || scale != self.scale else { return }
        self.width = width
        self.scale = scale
        places = PDFPagePlaces(aspects: aspects, width: width)
        for (page, height) in zip(pages, places.heights) {
            page.width = width
            page.height = height
        }
    }

    private func look(at scroller: ScrollViewer) {
        seen = (Double(scroller.verticalOffset), Double(scroller.viewportHeight))
        look()
    }

    private func look() {
        guard width > 0 else { return }
        let near = places.shown(from: seen.offset, height: seen.height)
        let kept = places.shown(from: seen.offset, height: seen.height, beside: 4)
        for index in drawn.keys.filter({ !kept.contains($0) }) {
            drawn[index] = nil
            pages[index].child = nil
        }
        let pixels = UInt32(min(4_096, (width * scale).rounded()))
        wanted = near.filter { drawn[$0] != pixels }.map { Drawn(page: $0, width: pixels) }
        guard !isDrawing, !wanted.isEmpty else { return }
        isDrawing = true
        Task { await draw() }
    }

    private func draw() async {
        while !wanted.isEmpty {
            let next = wanted.removeFirst(), bitmap = await render(next)
            drawn[next.page] = next.width
            guard let bitmap else { continue }
            let image = Image()
            image.source = bitmap
            image.stretch = .fill
            try? AutomationProperties.setName(image, "\(next.page + 1) / \(pages.count)")
            pages[next.page].child = image
        }
        isDrawing = false
    }

    private func render(_ next: Drawn) async -> BitmapImage? {
        do {
            let width = PDFPagePlaces.drawnWidth(next.width, aspect: aspects[next.page])
            return try await Self.bitmap(of: next.page, in: document) { _ in width }
        } catch {
            QAEventLog.shared.write("files pdf: page \(next.page + 1) not drawn: \(QAEventLog.masked(error))")
            return nil
        }
    }
}
