import Crypto
import Foundation
import WinSDK
import YardletRemote

enum WorkspaceFileReplacement {
    private static let waits: [TimeInterval] = [0.02, 0.05, 0.1, 0.2]
    private static let passing = [ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION, ERROR_ACCESS_DENIED, ERROR_USER_MAPPED_FILE]

    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func replace(path: String, in root: URL, with data: Data, expectedDigest: String, maximumBytes: Int,
                        authorize: () throws -> Void = {},
                        pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) throws {
        for wait in waits {
            do {
                return try replaceOnce(path: path, in: root, with: data, expectedDigest: expectedDigest,
                                       maximumBytes: maximumBytes, authorize: authorize)
            } catch let error as CocoaError where isHeld(error) { pause(wait) }
        }
        try replaceOnce(path: path, in: root, with: data, expectedDigest: expectedDigest, maximumBytes: maximumBytes,
                        authorize: authorize)
    }

    static func create(path: String, in root: URL, with data: Data, maximumBytes: Int) throws {
        guard data.count <= maximumBytes else { throw WorkspaceFileError.tooLarge }
        let names = PathRules.windows.names(path)
        guard let name = names.last, names.allSatisfy(ScopedFiles.isPlainName) else {
            throw WorkspaceFileError.outsideWorkspace
        }
        let scoped = ScopedFiles(root: root)
        var prefix: [String] = []
        for folder in names.dropLast() {
            let made = scoped.inFolder(prefix) { parent -> Bool? in
                if let existing = WindowsScopedFolder.openChild(folder, in: parent, directory: true) {
                    CloseHandle(existing.handle)
                    return true
                }
                _ = WindowsScopedFolder.child(parent, folder).withCString(encodedAs: UTF16.self) { CreateDirectoryW($0, nil) }
                guard let opened = WindowsScopedFolder.openChild(folder, in: parent, directory: true) else { return false }
                CloseHandle(opened.handle)
                return true
            }
            guard made == true else { throw WorkspaceFileError.outsideWorkspace }
            prefix.append(folder)
        }
        let created = try scoped.inFolder(prefix) { folder -> Bool? in
            let location = WindowsScopedFolder.child(folder, name)
            let handle = location.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_WRITE) | DWORD(DELETE), DWORD(FILE_SHARE_READ), nil,
                            DWORD(CREATE_NEW), DWORD(FILE_FLAG_OPEN_REPARSE_POINT) | DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else {
                let code = GetLastError()
                if code == DWORD(ERROR_FILE_EXISTS) || code == DWORD(ERROR_ALREADY_EXISTS) {
                    throw WorkspaceFileError.changedOnDisk
                }
                throw refusal(code, name)
            }
            var committed = false
            defer {
                if !committed { removeOnClose(handle) }
                CloseHandle(handle)
            }
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    var written: DWORD = 0
                    guard WriteFile(handle, bytes.baseAddress! + offset,
                                    DWORD(min(bytes.count - offset, 1 << 20)), &written, nil) else {
                        throw refusal(GetLastError(), name)
                    }
                    guard written > 0 else { throw WorkspaceFileError.notWritable }
                    offset += Int(written)
                }
            }
            guard FlushFileBuffers(handle) else { throw refusal(GetLastError(), name) }
            committed = true
            return true
        }
        guard created == true else { throw WorkspaceFileError.notWritable }
    }

    private static func isHeld(_ error: CocoaError) -> Bool {
        guard let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return passing.contains { Int($0) == cause.code }
    }

    private static func replaceOnce(path: String, in root: URL, with data: Data, expectedDigest: String, maximumBytes: Int,
                                    authorize: () throws -> Void) throws {
        let names = PathRules.windows.names(path)
        guard let name = names.last, ScopedFiles.isPlainName(name) else { throw WorkspaceFileError.notWritable }
        let replaced = try ScopedFiles(root: root).inFolder(Array(names.dropLast())) { folder -> Bool? in
            try replaceFile(name, in: folder, with: data, expectedDigest: expectedDigest,
                            maximumBytes: maximumBytes, authorize: authorize)
            return true
        }
        guard replaced == true else { throw WorkspaceFileError.notWritable }
    }

    private static func replaceFile(_ name: String, in folder: String, with data: Data, expectedDigest: String,
                                    maximumBytes: Int, authorize: () throws -> Void) throws {
        let location = WindowsScopedFolder.child(folder, name)
        guard let source = WindowsScopedFolder.openChild(name, in: folder, directory: false,
                                                         fileSharing: DWORD(FILE_SHARE_READ | FILE_SHARE_DELETE)) else {
            throw refusal(GetLastError(), name)
        }
        var sourceOpen = true
        defer { if sourceOpen { CloseHandle(source.handle) } }
        let original = source.information
        guard original.dwFileAttributes & DWORD(FILE_ATTRIBUTE_READONLY) == 0 else { throw WindowsFileOpening.readOnly(name) }
        guard digest(try WindowsFileOpening.contents(of: source.handle, upTo: maximumBytes + 1, .fileWriteUnknown, at: name)) == expectedDigest else {
            throw WorkspaceFileError.changedOnDisk
        }

        let kept = original.dwFileAttributes
            & DWORD(FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_SYSTEM | FILE_ATTRIBUTE_ARCHIVE | FILE_ATTRIBUTE_NOT_CONTENT_INDEXED)
        let temporary = WindowsScopedFolder.child(folder, ".yardlet-save-\(UUID().uuidString)")
        func create(_ access: DWORD) -> HANDLE? {
            temporary.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_WRITE) | DWORD(DELETE) | access, DWORD(FILE_SHARE_READ), nil,
                            DWORD(CREATE_NEW), DWORD(FILE_FLAG_OPEN_REPARSE_POINT) | DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
        }
        var output = create(DWORD(WRITE_DAC)), mayChangeAccess = true
        if output == INVALID_HANDLE_VALUE, GetLastError() == DWORD(ERROR_ACCESS_DENIED) {
            mayChangeAccess = false
            output = create(DWORD(READ_CONTROL))
        }
        guard let output, output != INVALID_HANDLE_VALUE else { throw refusal(GetLastError(), name) }
        var renamed = false
        defer {
            if !renamed { removeOnClose(output) }
            CloseHandle(output)
        }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                var written: DWORD = 0
                guard WriteFile(output, bytes.baseAddress! + offset, DWORD(min(bytes.count - offset, 1 << 20)), &written, nil) else {
                    throw refusal(GetLastError(), name)
                }
                guard written > 0 else { throw WorkspaceFileError.notWritable }
                offset += Int(written)
            }
        }
        var basic = FILE_BASIC_INFO()
        basic.CreationTime.QuadPart = LONGLONG(bitPattern: UInt64(original.ftCreationTime.dwHighDateTime) << 32
                                                   | UInt64(original.ftCreationTime.dwLowDateTime))
        basic.FileAttributes = kept == 0 ? DWORD(FILE_ATTRIBUTE_NORMAL) : kept
        guard SetFileInformationByHandle(output, FileBasicInfo, &basic, DWORD(MemoryLayout<FILE_BASIC_INFO>.size)),
              mayChangeAccess ? copyAccessList(from: source.handle, to: output) : hasSameAccess(source.handle, output) else {
            throw WorkspaceFileError.notWritable
        }
        guard FlushFileBuffers(output) else { throw refusal(GetLastError(), name) }

        guard WindowsScopedFolder.childFinalPath(of: output, in: folder) != nil,
              let current = WindowsScopedFolder.openChild(name, in: folder, directory: false,
                                                          access: DWORD(FILE_READ_ATTRIBUTES)) else {
            throw WorkspaceFileError.changedOnDisk
        }
        let now = current.information
        CloseHandle(current.handle)
        guard now.dwVolumeSerialNumber == original.dwVolumeSerialNumber, now.nFileIndexHigh == original.nFileIndexHigh,
              now.nFileIndexLow == original.nFileIndexLow else { throw WorkspaceFileError.changedOnDisk }
        try Task.checkCancellation()
        try authorize()

        if let error = move(output, over: location, whileOpen: true) {
            guard error == DWORD(ERROR_NOT_SUPPORTED) || error == DWORD(ERROR_INVALID_PARAMETER)
                    || error == DWORD(ERROR_INVALID_FUNCTION) || original.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 else {
                throw refusal(error, name)
            }
            CloseHandle(source.handle)
            sourceOpen = false
            if let error = move(output, over: location, whileOpen: false) { throw refusal(error, name) }
        }
        renamed = true
    }

    private static func refusal(_ code: DWORD, _ name: String) -> any Error {
        code == DWORD(ERROR_SUCCESS) ? WorkspaceFileError.notWritable : WindowsFileOpening.failure(code, .fileWriteUnknown, at: name)
    }

    private static func move(_ handle: HANDLE, over location: String, whileOpen: Bool) -> DWORD? {
        let name = Array(location.utf16)
        let size = MemoryLayout<FILE_RENAME_INFO>.stride + name.count * MemoryLayout<WCHAR>.size
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<FILE_RENAME_INFO>.alignment)
        defer { buffer.deallocate() }
        _ = buffer.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        buffer.storeBytes(of: whileOpen ? DWORD(0x3) : DWORD(0x1), as: DWORD.self)
        buffer.storeBytes(of: DWORD(name.count * MemoryLayout<WCHAR>.size),
                          toByteOffset: MemoryLayout<FILE_RENAME_INFO>.offset(of: \.FileNameLength)!, as: DWORD.self)
        name.withUnsafeBytes {
            (buffer + MemoryLayout<FILE_RENAME_INFO>.offset(of: \.FileName)!).copyMemory(from: $0.baseAddress!, byteCount: $0.count)
        }
        return SetFileInformationByHandle(handle, whileOpen ? FileRenameInfoEx : FileRenameInfo, buffer, DWORD(size))
            ? nil : GetLastError()
    }

    private static func copyAccessList(from source: HANDLE, to target: HANDLE) -> Bool {
        var volumeFlags: DWORD = 0
        guard GetVolumeInformationByHandleW(source, nil, 0, nil, nil, &volumeFlags, nil, 0) else { return false }
        guard volumeFlags & DWORD(FILE_PERSISTENT_ACLS) != 0 else { return true }
        return withAccessList(of: source) {
            SetKernelObjectSecurity(target, SECURITY_INFORMATION(DACL_SECURITY_INFORMATION), $0)
        } ?? false
    }

    private static func withAccessList<Value>(of handle: HANDLE, _ body: (PSECURITY_DESCRIPTOR) -> Value?) -> Value? {
        let information = SECURITY_INFORMATION(DACL_SECURITY_INFORMATION)
        var needed: DWORD = 0
        _ = GetKernelObjectSecurity(handle, information, nil, 0, &needed)
        guard needed > 0 else { return nil }
        let descriptor = UnsafeMutableRawPointer.allocate(byteCount: Int(needed), alignment: 8)
        defer { descriptor.deallocate() }
        guard GetKernelObjectSecurity(handle, information, descriptor, needed, &needed) else { return nil }
        return body(descriptor)
    }

    static func hasSameAccess(_ first: HANDLE, _ second: HANDLE) -> Bool {
        guard let one = accessRules(of: first), let other = accessRules(of: second) else { return false }
        return one == other
    }

    private static func accessRules(of handle: HANDLE) -> [[UInt8]]? {
        withAccessList(of: handle) { descriptor in
            var isPresent: WindowsBool = false, isDefault: WindowsBool = false
            var list: PACL?
            guard GetSecurityDescriptorDacl(descriptor, &isPresent, &list, &isDefault), isPresent.boolValue, let list else {
                return nil
            }
            var rules: [[UInt8]] = []
            for index in 0..<DWORD(list.pointee.AceCount) {
                var entry: LPVOID?
                guard GetAce(list, index, &entry), let entry else { return nil }
                let size = Int(entry.assumingMemoryBound(to: ACE_HEADER.self).pointee.AceSize)
                var rule = Array(UnsafeRawBufferPointer(start: entry, count: size))
                rule[1] &= ~UInt8(INHERITED_ACE)
                rules.append(rule)
            }
            return rules
        }
    }

    private static func removeOnClose(_ handle: HANDLE) {
        var information = FILE_DISPOSITION_INFO()
        withUnsafeMutableBytes(of: &information) { $0[0] = 1 }
        _ = SetFileInformationByHandle(handle, FileDispositionInfo, &information,
                                       DWORD(MemoryLayout<FILE_DISPOSITION_INFO>.size))
    }
}
