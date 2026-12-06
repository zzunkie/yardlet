import Foundation

extension Pipe {
    static func childInput() -> Pipe {
        let pipe = Pipe()
        #if canImport(Darwin)
        let writer = pipe.fileHandleForWriting.fileDescriptor
        _ = fcntl(writer, F_SETNOSIGPIPE, 1)
        _ = fcntl(writer, F_SETFD, fcntl(writer, F_GETFD) | FD_CLOEXEC)
        #endif
        return pipe
    }
}

extension FileHandle {
    static func childNullDevice() -> FileHandle {
        #if os(Windows)
        FileHandle(forUpdatingAtPath: #"\\.\NUL"#) ?? .nullDevice
        #else
        .nullDevice
        #endif
    }
}
