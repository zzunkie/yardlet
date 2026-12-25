import Foundation
#if os(Windows)
import WinSDK
#endif

extension Pipe {
    static func childInput() -> Pipe {
        let pipe = childOutput()
        #if canImport(Darwin)
        let writer = pipe.fileHandleForWriting.fileDescriptor
        _ = fcntl(writer, F_SETNOSIGPIPE, 1)
        _ = fcntl(writer, F_SETFD, fcntl(writer, F_GETFD) | FD_CLOEXEC)
        #endif
        return pipe
    }

    static func childOutput() -> Pipe {
        #if os(Windows)
        ChildStart.ownPipe()
        #else
        Pipe()
        #endif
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

extension Process {
    func runChild() throws {
        #if os(Windows)
        try ChildStart.run(self)
        #else
        try run()
        #endif
    }
}

#if os(Windows)
private enum ChildStart {
    private static let lock = NSLock()

    static func ownPipe() -> Pipe {
        lock.withLock {
            let pipe = Pipe()
            hand([pipe.fileHandleForReading, pipe.fileHandleForWriting], over: false)
            return pipe
        }
    }

    static func run(_ process: Process) throws {
        let ends = [(process.standardInput as? Pipe)?.fileHandleForReading,
                    (process.standardOutput as? Pipe)?.fileHandleForWriting,
                    (process.standardError as? Pipe)?.fileHandleForWriting].compactMap(\.self)
        try lock.withLock {
            hand(ends, over: true)
            do { try process.run() } catch {
                hand(ends, over: false)
                throw error
            }
        }
    }

    private static func hand(_ ends: [FileHandle], over isInherited: Bool) {
        let flag = DWORD(HANDLE_FLAG_INHERIT)
        for end in ends { SetHandleInformation(end._handle, flag, isInherited ? flag : 0) }
    }
}
#endif
