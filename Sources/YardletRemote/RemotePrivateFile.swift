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
        #elseif os(Windows)
        let source = Array(temporary.path.utf16) + [0]
        let destination = Array(fileURL.path.utf16) + [0]
        try KeptFile.patiently {
            let replaced = source.withUnsafeBufferPointer { from in
                destination.withUnsafeBufferPointer { to in
                    MoveFileExW(from.baseAddress, to.baseAddress, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
                }
            }
            guard replaced else { throw NSError(domain: "Win32", code: Int(GetLastError())) }
        }
        #else
        if FileManager.default.fileExists(atPath: fileURL.path) {
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temporary, options: [.usingNewMetadataOnly])
        } else {
            try FileManager.default.moveItem(at: temporary, to: fileURL)
        }
        #endif
    }
}

package enum KeptFile {
    private static let unread = Unread()
    private static let writeWaits: [TimeInterval] = [0.02, 0.05, 0.1, 0.2]
    private static let readWaits: [TimeInterval] = writeWaits + [0.4, 0.8]

    package static func exists(_ file: URL) -> Bool {
        let path = file.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: path) { return true }
        #if os(Windows)
        return file.path.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) } != INVALID_FILE_ATTRIBUTES
        #else
        return false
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

    package static func patiently<Value>(_ body: () throws -> Value) throws -> Value {
        try patiently(writeWaits, body)
    }

    private static func patiently<Value>(_ waits: [TimeInterval], _ body: () throws -> Value) throws -> Value {
        #if os(Windows)
        for wait in waits {
            do { return try body() } catch CocoaError.fileReadNoSuchFile {
                throw CocoaError(.fileReadNoSuchFile)
            } catch { Thread.sleep(forTimeInterval: wait) }
        }
        #endif
        return try body()
    }

    package static func prepareToReplace(_ file: URL) throws {
        guard unread.contains(file) else { return }
        guard !exists(file) || keepAside(file) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: file.path(percentEncoded: false)])
        }
        unread.remove(file)
    }

    package static func settle(_ file: URL) {
        unread.remove(file)
    }

    package static func setAside(_ file: URL) {
        if !keepAside(file) { unread.insert(file) }
    }

    @discardableResult
    package static func keepAside(_ file: URL) -> Bool {
        let manager = FileManager.default
        let written = (try? manager.attributesOfItem(atPath: file.path(percentEncoded: false)))?[.modificationDate] as? Date
        let name = "\(file.deletingPathExtension().lastPathComponent)-unreadable-\(Int((written ?? Date()).timeIntervalSince1970))"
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
