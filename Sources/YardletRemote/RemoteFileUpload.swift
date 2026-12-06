import Foundation

public enum RemoteFileUpload {
    public enum Failure: Error, Equatable, Sendable {
        case unreadable
        case tooLarge
        case refused(RemoteError?)
        case cancelled
    }

    @concurrent
    public static func send(_ url: URL, mediaType: String, uploadID: String = UUID().uuidString,
                            through send: @Sendable (RemoteUploadPart) async -> RemoteResponse) async -> Result<String, Failure> {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .failure(.unreadable) }
        defer { try? handle.close() }
        guard let size = try? Int(handle.seekToEnd()), size > 0 else { return .failure(.unreadable) }
        guard size <= RemoteProtocol.maxFileBytes else { return .failure(.tooLarge) }
        var offset = 0
        while offset < size {
            if Task.isCancelled { return .failure(.cancelled) }
            guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let data = try? handle.read(upToCount: RemoteProtocol.maxUploadPartBytes), !data.isEmpty else {
                return .failure(.unreadable)
            }
            let first = offset == 0
            let part = RemoteUploadPart(uploadID: uploadID, name: first ? url.lastPathComponent : nil,
                                        mediaType: first ? mediaType : nil, size: first ? size : nil, offset: offset, data: data)
            let response = await send(part)
            if Task.isCancelled { return .failure(.cancelled) }
            guard response.ok else { return .failure(.refused(response.error)) }
            guard let received = response.received, received > offset, received <= size else {
                return .failure(.refused(nil))
            }
            offset = received
        }
        return .success(uploadID)
    }
}
