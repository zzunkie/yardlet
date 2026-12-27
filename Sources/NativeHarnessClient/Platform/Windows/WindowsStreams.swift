import Foundation
import UWP
@preconcurrency import WindowsFoundation

enum WindowsStreams {
    nonisolated(nonsending) static func stream(_ data: Data) async throws -> InMemoryRandomAccessStream {
        let stream = WindowsComponents.memoryStream()
        let writer = DataWriter(try stream.getOutputStreamAt(0))
        try writer.writeBytes([UInt8](data))
        _ = try await writer.storeAsync()?.get()
        _ = try writer.detachStream()
        try stream.seek(0)
        return stream
    }

    nonisolated(nonsending) static func data(of stream: any IRandomAccessStream) async throws -> Data? {
        guard stream.size > 0, let size = UInt32(exactly: stream.size) else { return nil }
        try stream.seek(0)
        let buffer = Buffer(size)
        guard let filled = try await stream.readAsync(buffer, size, .none)?.get(), filled.length == size else { return nil }
        return withExtendedLifetime(filled) { Data([UInt8](filled.data)) }
    }
}
