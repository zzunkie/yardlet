import Foundation
import UWP
@preconcurrency import WindowsFoundation

struct PetFrameFit: Equatable, Sendable {
    static let side = PersonalAgentSpriteLayout.cellHeight

    let middleX: Double
    let middleY: Double
    let scale: Double

    init(firstCell pixels: [UInt8], stride: Int) {
        typealias Layout = PersonalAgentSpriteLayout
        var left = Layout.cellWidth, top = Layout.cellHeight, right = -1, bottom = -1
        for y in 0..<Layout.cellHeight {
            for x in 0..<Layout.cellWidth where pixels[y * stride + x * 4 + 3] > 0 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        if right < 0 { (left, top, right, bottom) = (0, 0, Layout.cellWidth - 1, Layout.cellHeight - 1) }
        let width = Double(right - left + 1), height = Double(bottom - top + 1)
        middleX = Double(left) + width / 2
        middleY = Double(top) + height / 2
        scale = min(Double(Layout.cellHeight) / max(width, height), Layout.maximumScale)
    }

    func cellPixel(_ x: Int, _ y: Int) -> (x: Int, y: Int)? {
        typealias Layout = PersonalAgentSpriteLayout
        let half = Double(Self.side) / 2
        let column = Int(((Double(x) + 0.5 - half) / scale + middleX).rounded(.down))
        let row = Int(((Double(y) + 0.5 - half) / scale + middleY).rounded(.down))
        guard (0..<Layout.cellWidth).contains(column), (0..<Layout.cellHeight).contains(row) else { return nil }
        return (column, row)
    }

    func square(of pixels: [UInt8], stride: Int, column: Int, row: Int) -> [UInt8] {
        typealias Layout = PersonalAgentSpriteLayout
        let columns = (0..<Self.side).map { cellPixel($0, Self.side / 2)?.x }
        var square = [UInt8](repeating: 0, count: Self.side * Self.side * 4)
        for y in 0..<Self.side {
            guard let line = cellPixel(Self.side / 2, y)?.y else { continue }
            let start = (row * Layout.cellHeight + line) * stride + column * Layout.cellWidth * 4
            for x in 0..<Self.side {
                guard let from = columns[x] else { continue }
                for part in 0..<4 { square[(y * Self.side + x) * 4 + part] = pixels[start + from * 4 + part] }
            }
        }
        return square
    }
}

struct WindowsPetFrames: Sendable {
    let pictures: [PersonalAgentSpriteLayout.Motion: [Data]]

    @concurrent nonisolated static func read(_ sheet: Data) async -> WindowsPetFrames? {
        typealias Layout = PersonalAgentSpriteLayout
        do {
            guard !sheet.isEmpty, let decoder = try await BitmapDecoder.createAsync(WindowsStreams.stream(sheet))?.get(),
                  Int(decoder.pixelWidth) == Layout.sheetWidth, Layout.sheetHeights.contains(Int(decoder.pixelHeight)),
                  let pixels = try await decoder.getPixelDataAsync(
                    .bgra8, .premultiplied, BitmapTransform(), .ignoreExifOrientation, .colorManageToSRgb)?.get()?
                    .detachPixelData() else { return nil }
            let stride = Layout.sheetWidth * 4
            guard pixels.count == stride * Int(decoder.pixelHeight) else { return nil }
            let fit = PetFrameFit(firstCell: pixels, stride: stride)
            var pictures: [Layout.Motion: [Data]] = [:]
            for motion in Layout.Motion.allCases {
                for column in motion.durations.indices {
                    guard let png = try await png(fit.square(of: pixels, stride: stride, column: column, row: motion.row))
                    else { return nil }
                    pictures[motion, default: []].append(png)
                }
            }
            return WindowsPetFrames(pictures: pictures)
        } catch {
            return nil
        }
    }

    private nonisolated(nonsending) static func png(_ pixels: [UInt8]) async throws -> Data? {
        let stream = InMemoryRandomAccessStream()
        defer { try? stream.close() }
        guard let encoder = try await BitmapEncoder.createAsync(BitmapEncoder.pngEncoderId, stream)?.get() else { return nil }
        let side = UInt32(PetFrameFit.side)
        try encoder.setPixelData(.bgra8, .premultiplied, side, side, 96, 96, pixels)
        try await encoder.flushAsync()?.get()
        return try await WindowsStreams.data(of: stream)
    }
}
