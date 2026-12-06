import AppKit
import XCTest

@MainActor
final class BlankFrameProbe {
    struct Frame: CustomStringConvertible {
        let time: TimeInterval
        let ink: Double
        let action: String
        var visible: CGRect = .zero
        var documentHeight: CGFloat = 0

        var description: String {
            String(format: "%.3fs %.4f y %.0f-%.0f of %.0f %@", time, ink, visible.minY, visible.maxY, documentHeight, action)
        }
    }

    struct BlankRun: CustomStringConvertible {
        let start: Int
        let count: Int
        let duration: TimeInterval
        let action: String
        var description: String {
            String(format: "%d frame(s) from #%d, %.0f ms, after %@", count, start, duration * 1000, action)
        }
    }

    static let blankInk = 0.008

    private let hosting: NSView
    private let conversation: () -> NSScrollView?
    private let runLoopMode: CFRunLoopMode
    private var displaySource: CFRunLoopSource?
    private var display: CFRunLoopObserver?
    private var probe: CFRunLoopObserver?
    private var started = Date()
    private(set) var frames: [Frame] = []
    var action = "start"
    var maximumFrames = 3000

    init(hosting: NSView, runLoopMode: CFRunLoopMode = .commonModes, conversation: @escaping () -> NSScrollView?) {
        self.hosting = hosting
        self.conversation = conversation
        self.runLoopMode = runLoopMode
        var context = CFRunLoopSourceContext()
        context.perform = { _ in }
        let source = CFRunLoopSourceCreate(nil, 0, &context)
        displaySource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, runLoopMode)
        let hosting = hosting
        let display = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_900_000) { _, _ in
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
        }
        self.display = display
        CFRunLoopAddObserver(CFRunLoopGetMain(), display, runLoopMode)
    }

    func record(_ action: String = "start") {
        frames = []
        started = Date()
        self.action = action
        guard probe == nil else { return }
        let probe = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_100_000) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.read() }
        }
        self.probe = probe
        CFRunLoopAddObserver(CFRunLoopGetMain(), probe, runLoopMode)
    }

    func stop() {
        if let probe { CFRunLoopRemoveObserver(CFRunLoopGetMain(), probe, runLoopMode) }
        probe = nil
    }

    func close() {
        stop()
        if let display { CFRunLoopRemoveObserver(CFRunLoopGetMain(), display, runLoopMode) }
        display = nil
        if let displaySource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), displaySource, runLoopMode)
            CFRunLoopSourceInvalidate(displaySource)
        }
        displaySource = nil
    }

    func run(_ action: String, for seconds: TimeInterval = 0, _ change: () -> Void = {}) {
        self.action = action
        change()
        if seconds > 0 { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    }

    var blankImageDirectory: URL?
    private var wroteBlankImage = false

    private func read() {
        guard frames.count < maximumFrames else { return }
        let scroll = conversation()
        var image: CGImage?
        let ink: Double
        if let scroll, blankImageDirectory != nil {
            ink = withUnsafeMutablePointer(to: &image) { Self.ink(scroll, image: $0) }
        } else {
            ink = scroll.map(Self.ink) ?? 0
        }
        var frame = Frame(time: Date().timeIntervalSince(started), ink: ink, action: action)
        if let scroll {
            frame.visible = scroll.contentView.bounds
            frame.documentHeight = scroll.documentView?.frame.height ?? 0
        }
        let wasBlank = frames.last.map { $0.ink < Self.blankInk } ?? false
        if ink < Self.blankInk, !wasBlank, let image, let directory = blankImageDirectory {
            try? WindowlessRender.writePNG(image, to: directory.appending(path: "blank-\(frames.count).png"))
        }
        frames.append(frame)
    }

    var blankFrames: [Int] { frames.indices.filter { frames[$0].ink < Self.blankInk } }

    var blankRuns: [BlankRun] {
        var runs: [BlankRun] = []
        var index = 0
        while index < frames.count {
            guard frames[index].ink < Self.blankInk else { index += 1; continue }
            let start = index
            while index < frames.count, frames[index].ink < Self.blankInk { index += 1 }
            let end = index < frames.count ? frames[index].time : Date().timeIntervalSince(started)
            runs.append(BlankRun(start: start, count: index - start, duration: end - frames[start].time,
                                 action: frames[start].action))
        }
        return runs
    }

    var longestBlank: TimeInterval { blankRuns.map(\.duration).max() ?? 0 }

    struct Summary {
        let frames: Int
        let blank: Int
        let blankAfterDrawn: Int
        let runs: Int
        let longest: TimeInterval
        let text: String
    }

    var result: Summary {
        let afterDrawn = frames.drop { $0.ink < Self.blankInk }.filter { $0.ink < Self.blankInk }.count
        return Summary(frames: frames.count, blank: blankFrames.count, blankAfterDrawn: afterDrawn,
                       runs: blankRuns.count, longest: longestBlank, text: summary)
    }

    var summary: String {
        let runs = blankRuns
        return "\(frames.count) frames, \(blankFrames.count) blank in \(runs.count) run(s)"
            + String(format: ", longest %.0f ms", longestBlank * 1000)
            + (runs.isEmpty ? "" : ": " + runs.prefix(6).map(\.description).joined(separator: "; "))
    }

    static func conversationScrollView(in root: NSView, minX: CGFloat = 0) -> NSScrollView? {
        func all(_ view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all)
        }
        var best: NSScrollView?
        var bestX = CGFloat.infinity
        for scroll in all(root) where !scroll.isHiddenOrHasHiddenAncestor && scroll.window != nil {
            let frame: CGRect = scroll.convert(scroll.bounds, to: root)
            guard frame.minX >= minX - 1, frame.height >= 160, frame.width >= 240 else { continue }
            if frame.minX < bestX - 1 { best = scroll; bestX = frame.minX }
        }
        return best
    }

    static func distance(_ scroll: NSScrollView) -> CGFloat {
        (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.maxY
    }

    static func ink(_ scroll: NSScrollView) -> Double {
        ink(scroll, image: nil)
    }

    static func ink(_ scroll: NSScrollView, image: UnsafeMutablePointer<CGImage?>?) -> Double {
        guard let layer = scroll.layer else { return 0 }
        let width = Int(scroll.bounds.width), height = Int(scroll.bounds.height)
        guard width > 80, height > 8,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return 0 }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        layer.render(in: context)
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        image?.pointee = context.makeImage()
        let bytesPerRow = context.bytesPerRow
        var drawn = 0, total = 0
        for y in stride(from: 4, to: height - 4, by: 3) {
            for x in stride(from: 40, to: width - 60, by: 3) {
                total += 1
                let red = data[y * bytesPerRow + x * 4], alpha = data[y * bytesPerRow + x * 4 + 3]
                if alpha > 0, red < 200 { drawn += 1 }
            }
        }
        return Double(drawn) / Double(max(total, 1))
    }
}
