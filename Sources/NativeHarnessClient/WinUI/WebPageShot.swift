import Foundation
import UWP
@preconcurrency import WindowsFoundation

struct WebPageShot: Equatable, Sendable {
    enum Format: Equatable, Sendable {
        case png
        case jpeg(quality: Double)
    }

    struct Part: Equatable, Sendable {
        let scale: Double
        let x: Double
        let y: Double
        let width: Int
        let height: Int
    }

    struct Seen: Equatable, Sendable {
        let width: Double
        let height: Double
        let pixelsPerPoint: Double
        let layoutWidth: Double
        let layoutHeight: Double

        init?(width: Double, height: Double, displayScale: Double, zoomPercent: Int, emulation: Emulation?) {
            let zoom = emulation == nil ? Double(zoomPercent) / 100 : 1
            guard width >= 1, height >= 1, displayScale > 0, zoom > 0 else { return nil }
            if let emulation {
                guard emulation.isPlain, abs(emulation.width - width) < 1, abs(emulation.height - height) < 1 else { return nil }
            }
            layoutWidth = (width / zoom).rounded(.up)
            layoutHeight = (height / zoom).rounded(.up)
            self.width = width / zoom
            self.height = height / zoom
            pixelsPerPoint = displayScale * zoom
        }

        func isWhole(_ size: (width: Int, height: Int)) -> Bool {
            abs(Double(size.width) - width * pixelsPerPoint) <= 2 && abs(Double(size.height) - height * pixelsPerPoint) <= 2
        }
    }

    struct Emulation: Equatable, Sendable {
        let width: Double
        let height: Double
        let isPlain: Bool

        init(_ params: String) {
            let asked = WebPageShot.value(params)
            width = asked?["width"]?.doubleValue ?? 0
            height = asked?["height"]?.doubleValue ?? 0
            isPlain = asked?["mobile"]?.boolValue != true && (asked?["deviceScaleFactor"]?.doubleValue ?? 0) == 0
                && (asked?["scale"]?.doubleValue ?? 1) == 1
        }
    }

    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let scale: Double
    let format: Format
    let isWhole: Bool
    private let goesBeyond: Bool

    init?(_ params: String, ofWholeView: Bool = false) {
        guard let asked = Self.value(params), asked["fromSurface"]?.boolValue != false else { return nil }
        let clip = asked["clip"]
        isWhole = clip == nil
        goesBeyond = asked["captureBeyondViewport"]?.boolValue == true
        if clip == nil {
            guard ofWholeView, !goesBeyond else { return nil }
        }
        let x = isWhole ? 0 : clip?["x"]?.doubleValue, y = isWhole ? 0 : clip?["y"]?.doubleValue
        let width = isWhole ? 1 : clip?["width"]?.doubleValue, height = isWhole ? 1 : clip?["height"]?.doubleValue
        guard let x, let y, let width, let height, width >= 1, height >= 1 else { return nil }
        let scale = clip?["scale"]?.doubleValue ?? 1
        guard scale > 0, scale <= 1 else { return nil }
        switch asked["format"]?.stringValue ?? "png" {
        case "png": format = .png
        case "jpeg": format = .jpeg(quality: min(max(asked["quality"]?.doubleValue ?? 80, 1), 100) / 100)
        default: return nil
        }
        (self.x, self.y, self.width, self.height, self.scale) = (x, y, width, height, scale)
    }

    var whole: String {
        format == .png ? #"{"format":"png","optimizeForSpeed":true}"# : #"{"format":"jpeg","quality":95}"#
    }

    func part(ofPageWith metrics: String, seen view: Seen? = nil) -> Part? {
        guard let metrics = Self.value(metrics), let seen = metrics["cssVisualViewport"],
              (seen["scale"]?.doubleValue ?? 1) == 1, (seen["zoom"]?.doubleValue ?? 1) == 1,
              let pageX = seen["pageX"]?.doubleValue, let pageY = seen["pageY"]?.doubleValue,
              let wide = seen["clientWidth"]?.doubleValue, let tall = seen["clientHeight"]?.doubleValue,
              let pixels = metrics["visualViewport"]?["clientWidth"]?.doubleValue, wide >= 1, pixels >= 1 else { return nil }
        let ratio = pixels / wide
        if isWhole { return view.flatMap { whole($0, ratio: ratio) } }
        let left = x - pageX, top = y - pageY
        let bar = !goesBeyond && abs(left) < 1 && abs(top) < 1 ? RemoteTabBridge.widestScrollBar : 0
        guard left > -1, top > -1, left + width < wide + bar + 1, top + height < tall + bar + 1 else { return nil }
        var reduced = scale
        if let view {
            guard wide < view.width + 1, tall < view.height + 1 else { return nil }
            reduced = scale * ratio / view.pixelsPerPoint
            guard reduced <= 1.0001 else { return nil }
            reduced = min(1, reduced)
        }
        return Part(scale: reduced, x: max(0, left) * ratio * scale, y: max(0, top) * ratio * scale,
                    width: max(1, Int((width * ratio * scale).rounded())), height: max(1, Int((height * ratio * scale).rounded())))
    }

    private func whole(_ view: Seen, ratio: Double) -> Part? {
        let density = ratio.isNaN ? 1 : (ratio * 100).rounded() / 100, reduced = density / view.pixelsPerPoint
        guard reduced <= 1.0001 else { return nil }
        return Part(scale: min(1, reduced), x: 0, y: 0, width: Int((view.layoutWidth * density).rounded(.up)),
                    height: Int((view.layoutHeight * density).rounded(.up)))
    }

    static func bounds(of part: Part, in size: (width: Int, height: Int)) -> (scaled: (width: Int, height: Int), bounds: BitmapBounds)? {
        var wide = max(1, Int((Double(size.width) * part.scale).rounded())), tall = max(1, Int((Double(size.height) * part.scale).rounded()))
        guard part.width <= wide + 2, part.height <= tall + 2 else { return nil }
        let width = part.width, height = part.height
        (wide, tall) = (max(wide, width), max(tall, height))
        let x = min(max(0, Int(part.x.rounded())), wide - width), y = min(max(0, Int(part.y.rounded())), tall - height)
        return ((wide, tall), BitmapBounds(x: UInt32(x), y: UInt32(y), width: UInt32(width), height: UInt32(height)))
    }

    @concurrent func answer(_ part: Part, from whole: String) async -> String? {
        guard let data = Self.picture(in: whole) else { return nil }
        return await answer(part, from: data)
    }

    static func picture(in answer: String) -> Data? {
        value(answer)?["data"]?.stringValue.flatMap { Data(base64Encoded: $0) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    @concurrent func answer(_ part: Part, from picture: Data, seen: Seen? = nil) async -> String? {
        guard let drawn = try? await draw(part, from: picture, seen: seen) else { return nil }
        return #"{"data":""# + drawn.base64EncodedString() + #""}"#
    }

    nonisolated(nonsending) func draw(_ part: Part, from picture: Data, seen: Seen? = nil) async throws -> Data? {
        guard let decoder = try await BitmapDecoder.createAsync(WindowsStreams.stream(picture))?.get(),
              seen?.isWhole((Int(decoder.pixelWidth), Int(decoder.pixelHeight))) != false,
              let (scaled, bounds) = Self.bounds(of: part, in: (Int(decoder.pixelWidth), Int(decoder.pixelHeight))) else { return nil }
        let transform = BitmapTransform()
        transform.scaledWidth = UInt32(scaled.width)
        transform.scaledHeight = UInt32(scaled.height)
        transform.interpolationMode = .fant
        transform.bounds = bounds
        guard let bitmap = try await decoder.getSoftwareBitmapAsync(
            .bgra8, format == .png ? .premultiplied : .ignore, transform, .ignoreExifOrientation, .doNotColorManage)?.get()
        else { return nil }
        defer { try? bitmap.close() }
        let stream = WindowsComponents.memoryStream()
        defer { try? stream.close() }
        guard let encoder = try await encoder(for: stream) else { return nil }
        try encoder.setSoftwareBitmap(bitmap)
        try await encoder.flushAsync()?.get()
        return try await WindowsStreams.data(of: stream)
    }

    private nonisolated(nonsending) func encoder(for stream: any IRandomAccessStream) async throws -> BitmapEncoder? {
        switch format {
        case .png: return try await BitmapEncoder.createAsync(BitmapEncoder.pngEncoderId, stream)?.get()
        case .jpeg(let quality):
            let options = BitmapPropertySet()
            _ = options.insert("ImageQuality", BitmapTypedValue(Float(quality), .single))
            return try await BitmapEncoder.createAsync(BitmapEncoder.jpegEncoderId, stream, options)?.get()
        }
    }

    private static func value(_ text: String) -> JSONValue? { try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }
}
