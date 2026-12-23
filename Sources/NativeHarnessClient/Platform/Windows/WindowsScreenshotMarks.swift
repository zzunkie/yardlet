import Foundation
import WinSDK

enum WindowsScreenshotMarks {
    private static let palette: [UInt32] = [0xE6266B, 0x1F70EB, 0x128C4D, 0xCC6605, 0x8040D9]

    @Sendable @concurrent
    static func marked(_ image: Data, format: String, marks: [BrowserAgentMark], cssWidth: Double) async -> Data? {
        draw(image, format: format, marks: marks, cssWidth: cssWidth)
    }

    static func draw(_ image: Data, format: String, marks: [BrowserAgentMark], cssWidth: Double) -> Data? {
        guard !marks.isEmpty, let plus = GDIPlus.shared, let picture = plus.picture(image) else { return nil }
        defer { plus.dispose(picture) }
        let size = plus.size(of: picture)
        guard size.width > 0, size.height > 0, let canvas = plus.canvas(of: picture) else { return nil }
        let width = Double(size.width), height = Double(size.height)
        let scale = cssWidth > 0 ? width / cssWidth : 1
        let line = max(1, (2 * scale).rounded())
        let boxes = marks.map { mark -> Box? in
            let left = max(0, (mark.box.x * scale).rounded(.down)), top = max(0, (mark.box.y * scale).rounded(.down))
            let right = min(width, ((mark.box.x + mark.box.width) * scale).rounded(.up))
            let bottom = min(height, ((mark.box.y + mark.box.height) * scale).rounded(.up))
            return right > left && bottom > top ? Box(x: left, y: top, width: right - left, height: bottom - top) : nil
        }
        for (index, box) in boxes.enumerated() {
            guard let box else { continue }
            let color = palette[index % palette.count]
            plus.fill(box, color: 0x1F00_0000 | color, on: canvas)
            plus.stroke(box, color: 0xF200_0000 | color, width: line, on: canvas)
        }
        let font = plus.font(size: 11 * scale)
        for (index, box) in boxes.enumerated() {
            guard let box, let font else { continue }
            let words = Array(marks[index].label.utf16), pad = 3 * scale
            let text = plus.measure(words, font: font, on: canvas)
            var badge = Box(x: box.x, y: 0, width: (text.width + 2 * pad).rounded(.up), height: (text.height + pad).rounded(.up))
            badge.y = box.y - badge.height < 0 ? box.y : box.y - badge.height
            badge.x = min(badge.x, max(0, width - badge.width))
            badge.y = min(badge.y, max(0, height - badge.height))
            plus.fill(badge, color: 0xFF00_0000 | palette[index % palette.count], on: canvas)
            plus.write(words, font: font, at: (badge.x + pad, badge.y + pad / 2), on: canvas)
        }
        if let font { plus.release(font) }
        plus.release(canvas)
        return plus.encoded(picture, format: format)
    }

    struct Box {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
    }
}

struct GDIPlus: @unchecked Sendable {
    typealias Object = UnsafeMutableRawPointer
    typealias Made = UnsafeMutablePointer<Object?>
    struct Font {
        var family: Object
        var font: Object
        var format: Object
    }

    static let shared = try? GDIPlus()
    private static let pixels: Int32 = 2

    private let fromStream: @convention(c) (UnsafeMutablePointer<IStream>?, Made) -> Int32
    private let imageWidth: @convention(c) (Object?, UnsafeMutablePointer<UInt32>) -> Int32
    private let imageHeight: @convention(c) (Object?, UnsafeMutablePointer<UInt32>) -> Int32
    private let graphics: @convention(c) (Object?, Made) -> Int32
    private let textHint: @convention(c) (Object?, Int32) -> Int32
    private let solidFill: @convention(c) (UInt32, Made) -> Int32
    private let deleteBrush: @convention(c) (Object?) -> Int32
    private let fillRectangle: @convention(c) (Object?, Object?, Float, Float, Float, Float) -> Int32
    private let pen: @convention(c) (UInt32, Float, Int32, Made) -> Int32
    private let deletePen: @convention(c) (Object?) -> Int32
    private let drawRectangle: @convention(c) (Object?, Object?, Float, Float, Float, Float) -> Int32
    private let family: @convention(c) (UnsafePointer<WCHAR>, Object?, Made) -> Int32
    private let deleteFamily: @convention(c) (Object?) -> Int32
    private let makeFont: @convention(c) (Object?, Float, Int32, Int32, Made) -> Int32
    private let deleteFont: @convention(c) (Object?) -> Int32
    private let typographic: @convention(c) (Made) -> Int32
    private let measureText: @convention(c) (Object?, UnsafePointer<WCHAR>, Int32, Object?, UnsafePointer<Float>, Object?,
                                             UnsafeMutablePointer<Float>, Object?, Object?) -> Int32
    private let drawText: @convention(c) (Object?, UnsafePointer<WCHAR>, Int32, Object?, UnsafePointer<Float>, Object?, Object?) -> Int32
    private let save: @convention(c) (Object?, UnsafeMutablePointer<IStream>?, UnsafePointer<GUID>, UnsafeRawPointer?) -> Int32
    private let disposeImage: @convention(c) (Object?) -> Int32
    private let deleteGraphics: @convention(c) (Object?) -> Int32

    private struct Missing: Error {}

    private init() throws {
        guard let module = LoadLibraryExW(Self.wide("gdiplus.dll"), nil, DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32)) else { throw Missing() }
        func find<F>(_ name: String) throws -> F {
            guard let address = GetProcAddress(module, name) else { throw Missing() }
            return unsafeBitCast(address, to: F.self)
        }
        fromStream = try find("GdipCreateBitmapFromStream")
        imageWidth = try find("GdipGetImageWidth")
        imageHeight = try find("GdipGetImageHeight")
        graphics = try find("GdipGetImageGraphicsContext")
        textHint = try find("GdipSetTextRenderingHint")
        solidFill = try find("GdipCreateSolidFill")
        deleteBrush = try find("GdipDeleteBrush")
        fillRectangle = try find("GdipFillRectangle")
        pen = try find("GdipCreatePen1")
        deletePen = try find("GdipDeletePen")
        drawRectangle = try find("GdipDrawRectangle")
        family = try find("GdipCreateFontFamilyFromName")
        deleteFamily = try find("GdipDeleteFontFamily")
        makeFont = try find("GdipCreateFont")
        deleteFont = try find("GdipDeleteFont")
        typographic = try find("GdipStringFormatGetGenericTypographic")
        measureText = try find("GdipMeasureString")
        drawText = try find("GdipDrawString")
        save = try find("GdipSaveImageToStream")
        disposeImage = try find("GdipDisposeImage")
        deleteGraphics = try find("GdipDeleteGraphics")
        let startup: @convention(c) (UnsafeMutablePointer<UInt>, UnsafeRawPointer, Object?) -> Int32 = try find("GdiplusStartup")
        var token: UInt = 0
        let input: [UInt64] = [1, 0, 0]
        guard input.withUnsafeBytes({ startup(&token, $0.baseAddress!, nil) }) == 0 else { throw Missing() }
    }

    private static func wide(_ text: String) -> [WCHAR] { Array(text.utf16) + [0] }
}

extension GDIPlus {
    private func made(_ make: (Made) -> Int32) -> Object? {
        var object: Object?
        return make(&object) == 0 ? object : nil
    }

    func picture(_ data: Data) -> Object? {
        guard let stream = Self.stream(data) else { return nil }
        defer { _ = stream.pointee.lpVtbl.pointee.Release(stream) }
        return made { fromStream(stream, $0) }
    }

    func dispose(_ picture: Object) { _ = disposeImage(picture) }

    func size(of picture: Object) -> (width: Int, height: Int) {
        var width: UInt32 = 0, height: UInt32 = 0
        guard imageWidth(picture, &width) == 0, imageHeight(picture, &height) == 0 else { return (0, 0) }
        return (Int(width), Int(height))
    }

    func canvas(of picture: Object) -> Object? {
        let canvas = made { graphics(picture, $0) }
        if let canvas { _ = textHint(canvas, 4) }
        return canvas
    }

    func release(_ canvas: Object) { _ = deleteGraphics(canvas) }

    func fill(_ box: WindowsScreenshotMarks.Box, color: UInt32, on canvas: Object) {
        guard let brush = made({ solidFill(color, $0) }) else { return }
        _ = fillRectangle(canvas, brush, Float(box.x), Float(box.y), Float(box.width), Float(box.height))
        _ = deleteBrush(brush)
    }

    func stroke(_ box: WindowsScreenshotMarks.Box, color: UInt32, width: Double, on canvas: Object) {
        guard let pen = made({ self.pen(color, Float(width), Self.pixels, $0) }) else { return }
        _ = drawRectangle(canvas, pen, Float(box.x + width / 2), Float(box.y + width / 2),
                          Float(max(1, box.width - width)), Float(max(1, box.height - width)))
        _ = deletePen(pen)
    }

    func font(size: Double) -> Font? {
        guard let family = made({ self.family(Self.wide("Segoe UI"), nil, $0) }) else { return nil }
        guard let font = made({ makeFont(family, Float(size), 1, Self.pixels, $0) }), let format = made(typographic) else {
            _ = deleteFamily(family)
            return nil
        }
        return Font(family: family, font: font, format: format)
    }

    func release(_ font: Font) {
        _ = deleteFont(font.font)
        _ = deleteFamily(font.family)
    }

    func measure(_ words: [WCHAR], font: Font, on canvas: Object) -> (width: Double, height: Double) {
        let room: [Float] = [0, 0, 10_000, 10_000]
        var taken: [Float] = [0, 0, 0, 0]
        _ = measureText(canvas, words, Int32(words.count), font.font, room, font.format, &taken, nil, nil)
        return (Double(taken[2]), Double(taken[3]))
    }

    func write(_ words: [WCHAR], font: Font, at place: (x: Double, y: Double), on canvas: Object) {
        guard let brush = made({ solidFill(0xFFFF_FFFF, $0) }) else { return }
        let room: [Float] = [Float(place.x), Float(place.y), 10_000, 10_000]
        _ = drawText(canvas, words, Int32(words.count), font.font, room, font.format, brush)
        _ = deleteBrush(brush)
    }

    func encoded(_ picture: Object, format: String) -> Data? {
        guard let stream = Self.stream(nil) else { return nil }
        defer { _ = stream.pointee.lpVtbl.pointee.Release(stream) }
        var kind = Self.encoder(format == "jpeg" ? 1 : 6)
        var quality: UInt32 = 80
        let saved = withUnsafePointer(to: &quality) { value -> Int32 in
            guard format == "jpeg" else { return save(picture, stream, &kind, nil) }
            var settings = [UInt64](repeating: 0, count: 5)
            settings[0] = 1
            settings[1] = 0x452D_FA4A_1D5B_E4B5
            settings[2] = 0xEBE7_0551_B35D_DD9C
            settings[3] = 1 | 4 << 32
            settings[4] = UInt64(UInt(bitPattern: value))
            return settings.withUnsafeBytes { save(picture, stream, &kind, $0.baseAddress) }
        }
        return saved == 0 ? Self.contents(of: stream) : nil
    }

    private static func encoder(_ last: UInt32) -> GUID {
        GUID(Data1: 0x557C_F400 + last, Data2: 0x1A04, Data3: 0x11D3,
             Data4: (0x9A, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E))
    }

    private static func stream(_ data: Data?) -> UnsafeMutablePointer<IStream>? {
        var stream: UnsafeMutablePointer<IStream>?
        guard CreateStreamOnHGlobal(nil, true, &stream) == S_OK, let stream else { return nil }
        guard let data else { return stream }
        var written: ULONG = 0
        let result = data.withUnsafeBytes { bytes in
            stream.pointee.lpVtbl.pointee.Write(stream, bytes.baseAddress, ULONG(bytes.count), &written)
        }
        guard result == S_OK, Int(written) == data.count, rewind(stream) else {
            _ = stream.pointee.lpVtbl.pointee.Release(stream)
            return nil
        }
        return stream
    }

    private static func rewind(_ stream: UnsafeMutablePointer<IStream>) -> Bool {
        stream.pointee.lpVtbl.pointee.Seek(stream, LARGE_INTEGER(QuadPart: 0), DWORD(STREAM_SEEK_SET.rawValue), nil) == S_OK
    }

    private static func contents(of stream: UnsafeMutablePointer<IStream>) -> Data? {
        var about = STATSTG()
        guard stream.pointee.lpVtbl.pointee.Stat(stream, &about, DWORD(STATFLAG_NONAME.rawValue)) == S_OK, rewind(stream) else { return nil }
        var data = Data(count: Int(about.cbSize.QuadPart)), read: ULONG = 0
        let result = data.withUnsafeMutableBytes { bytes in
            stream.pointee.lpVtbl.pointee.Read(stream, bytes.baseAddress, ULONG(bytes.count), &read)
        }
        return result == S_OK && Int(read) == data.count ? data : nil
    }
}
