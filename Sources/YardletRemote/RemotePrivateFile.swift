import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

enum RemotePrivateFile {
    static func write(_ data: Data, to fileURL: URL) throws {
        let folder = fileURL.deletingLastPathComponent()
        try KeptFile.prepareToReplace(fileURL)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        #if os(Windows)
        try KeptFile.replace(fileURL, with: data)
        #else
        let temporary = folder.appendingPathComponent(".remote-state-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        #if canImport(Darwin) || canImport(Glibc)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        #else
        try Data().write(to: temporary, options: [.withoutOverwriting])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        let handle = try FileHandle(forWritingTo: temporary)
        #endif
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        #if canImport(Darwin) || canImport(Glibc)
        guard rename(temporary.path, fileURL.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        #else
        if FileManager.default.fileExists(atPath: fileURL.path) {
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temporary, options: [.usingNewMetadataOnly])
        } else {
            try FileManager.default.moveItem(at: temporary, to: fileURL)
        }
        #endif
        #endif
    }
}

package enum KeptFile {
    private static let unread = Unread()
    private static let uncopied = Unread()
    private static let writeWaits: [TimeInterval] = [0.02, 0.05, 0.1, 0.2]
    private static let readWaits: [TimeInterval] = writeWaits + [0.4, 0.8]
    private static let lasting: [CocoaError.Code] = [.fileReadNoSuchFile, .fileNoSuchFile, .fileWriteOutOfSpace, .fileWriteVolumeReadOnly]

    package static func exists(_ file: URL) -> Bool {
        #if os(Windows)
        GetFileAttributesW(wide(file)) != INVALID_FILE_ATTRIBUTES
        #else
        FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        #endif
    }

    package static func read(_ file: URL) throws -> Data? {
        do {
            let data = try patiently(readWaits) { try Data(contentsOf: file) }
            unread.remove(file)
            return data
        } catch CocoaError.fileReadNoSuchFile {
            unread.remove(file)
            return nil
        } catch {
            unread.insert(file)
            throw error
        }
    }

    package static func remove(_ file: URL) throws {
        guard exists(file) else { return }
        try prepareToReplace(file)
        try patiently { try FileManager.default.removeItem(at: file) }
    }

    package static func replace(_ file: URL, with data: Data) throws {
        #if os(Windows)
        let letters = (0..<6).map { _ in "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".randomElement()! }
        let name = ".dat.nosync\(String(GetCurrentProcessId(), radix: 16, uppercase: true)).\(String(letters))"
        let staged = wide(file.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory))
        var isStaged = false
        defer { DeleteFileW(staged) }
        try patiently {
            if !isStaged { try stage(data, at: staged, for: file) }
            isStaged = true
            try move(staged, onto: wide(file), for: file)
        }
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }

    package static func move(_ source: URL, onto target: URL) throws {
        #if os(Windows)
        try patiently { try move(wide(source), onto: wide(target), for: target) }
        #elseif canImport(Darwin) || canImport(Glibc)
        guard rename(source.path(percentEncoded: false), target.path(percentEncoded: false)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        #else
        if exists(target) {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: source, options: [.usingNewMetadataOnly])
        } else {
            try FileManager.default.moveItem(at: source, to: target)
        }
        #endif
    }

    #if os(Windows)
    private static func stage(_ data: Data, at staged: [UInt16], for file: URL) throws {
        guard let handle = CreateFileW(staged, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ), nil, DWORD(CREATE_ALWAYS),
                                       DWORD(FILE_ATTRIBUTE_NORMAL), nil),
              handle != INVALID_HANDLE_VALUE else { throw notSaved(file, GetLastError()) }
        defer { CloseHandle(handle) }
        try data.withUnsafeBytes { bytes in
            var start = 0
            while start < bytes.count {
                var count: DWORD = 0
                guard WriteFile(handle, bytes.baseAddress! + start, DWORD(min(bytes.count - start, 1 << 26)), &count, nil),
                      count > 0 else { throw notSaved(file, GetLastError()) }
                start += Int(count)
            }
        }
        guard !FlushFileBuffers(handle) else { return }
        let code = GetLastError()
        guard unflushable.contains(Int32(bitPattern: code)) else { throw notSaved(file, code) }
    }

    private static func move(_ staged: [UInt16], onto target: [UInt16], for file: URL) throws {
        guard let handle = CreateFileW(staged, DWORD(DELETE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                                       DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil),
              handle != INVALID_HANDLE_VALUE else { throw notSaved(file, GetLastError()) }
        let code = rename(handle, to: target)
        CloseHandle(handle)
        guard let code else { return }
        guard code != ERROR_ACCESS_DENIED, code != ERROR_SHARING_VIOLATION else { throw notSaved(file, code) }
        let attributes = GetFileAttributesW(target)
        let isProtected = attributes != INVALID_FILE_ATTRIBUTES
            && attributes & DWORD(FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_DIRECTORY) == DWORD(FILE_ATTRIBUTE_READONLY)
        if isProtected { SetFileAttributesW(target, attributes & ~DWORD(FILE_ATTRIBUTE_READONLY)) }
        guard MoveFileExW(staged, target, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) else {
            let code = GetLastError()
            if isProtected { SetFileAttributesW(target, attributes) }
            throw notSaved(file, code)
        }
    }

    private static let renameFlagIgnoringReadOnly: Int32 = 0x40
    private static let unflushable = [ERROR_INVALID_FUNCTION, ERROR_NOT_SUPPORTED, ERROR_INVALID_PARAMETER, ERROR_CALL_NOT_IMPLEMENTED]

    private static func rename(_ handle: HANDLE, to target: [UInt16]) -> DWORD? {
        let nameSize = (target.count - 1) * MemoryLayout<UInt16>.size
        let size = MemoryLayout<FILE_RENAME_INFO>.size + target.count * MemoryLayout<UInt16>.size
        return withUnsafeTemporaryAllocation(byteCount: size, alignment: MemoryLayout<FILE_RENAME_INFO>.alignment) { buffer in
            guard let start = buffer.baseAddress, let place = MemoryLayout<FILE_RENAME_INFO>.offset(of: \.FileName) else {
                return DWORD(ERROR_INVALID_PARAMETER)
            }
            let info = start.bindMemory(to: FILE_RENAME_INFO.self, capacity: 1)
            info.pointee.Flags = DWORD(FILE_RENAME_FLAG_POSIX_SEMANTICS | FILE_RENAME_FLAG_REPLACE_IF_EXISTS
                | renameFlagIgnoringReadOnly)
            info.pointee.RootDirectory = nil
            info.pointee.FileNameLength = DWORD(nameSize)
            target.withUnsafeBytes { start.advanced(by: place).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            return SetFileInformationByHandle(handle, FileRenameInfoEx, info, DWORD(size)) ? nil : GetLastError()
        }
    }

    private static func notSaved(_ file: URL, _ code: DWORD) -> any Error {
        let reason: CocoaError.Code = switch Int32(bitPattern: code) {
        case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND: .fileNoSuchFile
        case ERROR_ACCESS_DENIED: .fileWriteNoPermission
        case ERROR_DISK_FULL, ERROR_HANDLE_DISK_FULL: .fileWriteOutOfSpace
        case ERROR_WRITE_PROTECT: .fileWriteVolumeReadOnly
        default: .fileWriteUnknown
        }
        return refusal(reason, file, code)
    }

    static func wide(_ file: URL) -> [UInt16] { Array(extendedPath(of: file).utf16) + [0] }

    static func extendedPath(of file: URL, from length: Int = 240) -> String {
        let written = PathRules.current.nativePath(of: file)
        var path = written.withCString(encodedAs: UTF16.self) { name in
            let size = GetFullPathNameW(name, 0, nil, nil)
            let letters = [UInt16](unsafeUninitializedCapacity: Int(size)) { buffer, count in
                count = min(Int(GetFullPathNameW(name, size, buffer.baseAddress, nil)), buffer.count)
            }
            return letters.isEmpty ? written : String(decoding: letters, as: UTF16.self)
        }
        if path.utf16.count >= length, !path.hasPrefix(#"\\?\"#) {
            path = path.hasPrefix(#"\\"#) ? #"\\?\UNC\"# + path.dropFirst(2) : #"\\?\"# + path
        }
        return path
    }

    static func openLong(_ file: URL) throws -> FileHandle {
        let handle = wide(file).withUnsafeBufferPointer {
            CreateFileW($0.baseAddress, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                        DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw notRead(file, GetLastError()) }
        let descriptor = _open_osfhandle(intptr_t(bitPattern: handle), 0)
        guard descriptor >= 0 else {
            CloseHandle(handle)
            throw notRead(file, DWORD(ERROR_TOO_MANY_OPEN_FILES))
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func notRead(_ file: URL, _ code: DWORD) -> any Error {
        let reason: CocoaError.Code = switch Int32(bitPattern: code) {
        case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND: .fileReadNoSuchFile
        case ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION: .fileReadNoPermission
        default: .fileReadUnknown
        }
        return refusal(reason, file, code)
    }

    private static func refusal(_ reason: CocoaError.Code, _ file: URL, _ code: DWORD) -> any Error {
        CocoaError(reason, userInfo: [NSFilePathErrorKey: PathRules.current.nativePath(of: file),
                                      NSUnderlyingErrorKey: NSError(domain: "org.swift.Foundation.WindowsError", code: Int(code))])
    }
    #endif

    package static func freeSpace(at folder: URL) -> Int64? {
        #if canImport(Darwin)
        (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        #else
        ((try? FileManager.default.attributesOfFileSystem(forPath: folder.path))?[.systemFreeSize] as? NSNumber)?.int64Value
        #endif
    }

    package static func patiently<Value>(_ body: () throws -> Value) throws -> Value {
        try patiently(writeWaits, body)
    }

    private static func patiently<Value>(_ waits: [TimeInterval], _ body: () throws -> Value) throws -> Value {
        #if os(Windows)
        for wait in waits {
            do { return try body() } catch let error as CocoaError where lasting.contains(error.code) {
                throw error
            } catch { Thread.sleep(forTimeInterval: wait) }
        }
        #endif
        return try body()
    }

    package static func prepareToReplace(_ file: URL) throws {
        guard unread.contains(file) || uncopied.contains(file) else { return }
        guard !exists(file) || keepAside(file) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: file.path(percentEncoded: false)])
        }
        settle(file)
    }

    package static func settle(_ file: URL) {
        unread.remove(file)
        uncopied.remove(file)
    }

    package static func setAside(_ file: URL) {
        if keepAside(file) { uncopied.remove(file) } else { uncopied.insert(file) }
    }

    private static func asideStart(of file: URL) -> String { file.deletingPathExtension().lastPathComponent + "-unreadable-" }

    package static func copiesAside(of file: URL) -> [URL] {
        let folder = file.deletingLastPathComponent(), start = asideStart(of: file)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
            .filter { $0.hasPrefix(start) && $0.hasSuffix("." + file.pathExtension) }
            .map { folder.appending(path: $0, directoryHint: .notDirectory) }
    }

    @discardableResult
    package static func keepAside(_ file: URL) -> Bool {
        let manager = FileManager.default
        let written = (try? manager.attributesOfItem(atPath: file.path(percentEncoded: false)))?[.modificationDate] as? Date
        let name = asideStart(of: file) + String(Int((written ?? Date()).timeIntervalSince1970))
        let aside = file.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(file.pathExtension)
        if exists(aside) { return true }
        do { try manager.copyItem(at: file, to: aside) } catch {
            do { try manager.moveItem(at: file, to: aside) } catch { return false }
        }
        return true
    }

    private final class Unread: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: Set<String> = []

        private func key(_ file: URL) -> String { file.standardizedFileURL.path }

        func insert(_ file: URL) { lock.withLock { _ = paths.insert(key(file)) } }
        func remove(_ file: URL) { lock.withLock { _ = paths.remove(key(file)) } }
        func contains(_ file: URL) -> Bool { lock.withLock { paths.contains(key(file)) } }
    }
}

extension FileHandle {
    public static func reading(_ file: URL) throws -> FileHandle {
        #if os(Windows)
        if PathRules.current.nativePath(of: file).utf16.count >= 240 { return try KeptFile.openLong(file) }
        #endif
        return try FileHandle(forReadingFrom: file)
    }
}

extension URL {
    public func fileValues(forKeys keys: Set<URLResourceKey>) throws -> URLResourceValues {
        #if os(Windows)
        if isFileURL, PathRules.current.nativePath(of: self).utf16.count >= 240 {
            return try URL(filePath: KeptFile.extendedPath(of: self), directoryHint: .notDirectory).resourceValues(forKeys: keys)
        }
        #endif
        return try resourceValues(forKeys: keys)
    }
}
