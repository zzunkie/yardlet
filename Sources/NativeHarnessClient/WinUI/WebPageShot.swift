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

    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let scale: Double
    let format: Format

    init?(_ params: String) {
        guard let asked = Self.value(params), asked["fromSurface"]?.boolValue != false, let clip = asked["clip"],
              let x = clip["x"]?.doubleValue, let y = clip["y"]?.doubleValue, let width = clip["width"]?.doubleValue,
              let height = clip["height"]?.doubleValue, width >= 1, height >= 1 else { return nil }
        let scale = clip["scale"]?.doubleValue ?? 1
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

    func part(ofPageWith metrics: String) -> Part? {
        guard let metrics = Self.value(metrics), let seen = metrics["cssVisualViewport"],
              (seen["scale"]?.doubleValue ?? 1) == 1, (seen["zoom"]?.doubleValue ?? 1) == 1,
              let pageX = seen["pageX"]?.doubleValue, let pageY = seen["pageY"]?.doubleValue,
              let wide = seen["clientWidth"]?.doubleValue, let tall = seen["clientHeight"]?.doubleValue,
              let pixels = metrics["visualViewport"]?["clientWidth"]?.doubleValue, wide >= 1, pixels >= 1 else { return nil }
        let left = x - pageX, top = y - pageY
        guard left > -1, top > -1, left + width < wide + 1, top + height < tall + 1 else { return nil }
        let ratio = pixels / wide
        return Part(scale: scale, x: max(0, left) * ratio * scale, y: max(0, top) * ratio * scale,
                    width: max(1, Int((width * ratio * scale).rounded())), height: max(1, Int((height * ratio * scale).rounded())))
    }

    static func bounds(of part: Part, in size: (width: Int, height: Int)) -> (scaled: (width: Int, height: Int), bounds: BitmapBounds)? {
        let wide = max(1, Int((Double(size.width) * part.scale).rounded())), tall = max(1, Int((Double(size.height) * part.scale).rounded()))
        guard part.width <= wide + 1, part.height <= tall + 1 else { return nil }
        let width = min(part.width, wide), height = min(part.height, tall)
        let x = min(max(0, Int(part.x.rounded())), wide - width), y = min(max(0, Int(part.y.rounded())), tall - height)
        return ((wide, tall), BitmapBounds(x: UInt32(x), y: UInt32(y), width: UInt32(width), height: UInt32(height)))
    }

    @concurrent func answer(_ part: Part, from whole: String) async -> String? {
        guard let data = Self.value(whole)?["data"]?.stringValue.flatMap({ Data(base64Encoded: $0) }), !data.isEmpty,
              let drawn = try? await draw(part, from: data) else { return nil }
        return #"{"data":""# + drawn.base64EncodedString() + #""}"#
    }

    nonisolated(nonsending) func draw(_ part: Part, from picture: Data) async throws -> Data? {
        guard let decoder = try await BitmapDecoder.createAsync(WindowsStreams.stream(picture))?.get(),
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
