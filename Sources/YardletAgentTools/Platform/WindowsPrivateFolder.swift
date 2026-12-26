#if os(Windows)
import Foundation
import WinSDK

package enum WindowsPrivateFolder {
    package static func prepare(_ path: String) throws {
        let folder = native(path)
        let security = try Security(inherited: true)
        defer { security.free() }
        guard !security.makeFolder(folder) else { return }
        let code = GetLastError()
        guard code == DWORD(ERROR_ALREADY_EXISTS) else { throw UnixSocketError.system("mkdir", Int32(bitPattern: code)) }
        let kind = folder.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard kind != INVALID_FILE_ATTRIBUTES, kind & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0,
              kind & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0,
              read(folder, { owner(of: $0) }) == security.user else { throw UnixSocketError.unsafeDirectory(folder) }
        guard !isPrivate(folder) else { return }
        security.protect(folder)
        guard isPrivate(folder) else { throw UnixSocketError.unsafeDirectory(folder) }
    }

    package static func isPrivate(_ path: String) -> Bool {
        guard let user = WindowsNamedPipe.currentUserSID() else { return false }
        return read(native(path)) { owner(of: $0) == user && admits(only: user, $0) } ?? false
    }

    package static func write(_ data: Data, to path: String) throws {
        let file = native(path)
        let staged = "\(file)-\(Foundation.UUID().uuidString)"
        let security = try Security(inherited: false)
        defer { security.free() }
        guard let handle = security.makeFile(staged) else { throw failure("open") }
        var written: DWORD = 0
        let isWritten = data.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &written, nil) }
        let writeFailure = failure("write")
        CloseHandle(handle)
        guard isWritten, Int(written) == data.count else {
            remove(staged)
            throw writeFailure
        }
        let isMoved = staged.withCString(encodedAs: UTF16.self) { from in
            file.withCString(encodedAs: UTF16.self) { MoveFileExW(from, $0, DWORD(MOVEFILE_REPLACE_EXISTING)) }
        }
        guard isMoved else {
            let moveFailure = failure("rename")
            remove(staged)
            throw moveFailure
        }
    }

    package static func remove(_ path: String) {
        _ = native(path).withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
    }

    package static func native(_ path: String) -> String {
        var path = path
        let start = path.utf8.prefix(3).map { $0 }
        if start.count == 3, start[0] == UInt8(ascii: "/"), start[2] == UInt8(ascii: ":") { path.removeFirst() }
        path = path.replacingOccurrences(of: "/", with: #"\"#)
        while path.count > 3, path.hasSuffix(#"\"#) { path.removeLast() }
        return path
    }

    static func isOwnedByThisUser(_ handle: HANDLE) -> Bool {
        guard let user = WindowsNamedPipe.currentUserSID() else { return false }
        let wanted = DWORD(OWNER_SECURITY_INFORMATION)
        var size: DWORD = 0
        _ = GetKernelObjectSecurity(handle, wanted, nil, 0, &size)
        guard size > 0 else { return false }
        let descriptor = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { descriptor.deallocate() }
        guard GetKernelObjectSecurity(handle, wanted, descriptor, size, &size) else { return false }
        return owner(of: descriptor) == user
    }

    private static func failure(_ call: String) -> UnixSocketError {
        .system(call, Int32(bitPattern: GetLastError()))
    }

    private static func read<T>(_ path: String, _ answer: (PSECURITY_DESCRIPTOR) -> T?) -> T? {
        let wanted = DWORD(OWNER_SECURITY_INFORMATION) | DWORD(DACL_SECURITY_INFORMATION)
        return path.withCString(encodedAs: UTF16.self) { name in
            var size: DWORD = 0
            _ = GetFileSecurityW(name, wanted, nil, 0, &size)
            guard size > 0 else { return nil }
            let descriptor = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
            defer { descriptor.deallocate() }
            guard GetFileSecurityW(name, wanted, descriptor, size, &size) else { return nil }
            return answer(descriptor)
        }
    }

    private static func owner(of descriptor: PSECURITY_DESCRIPTOR) -> String? {
        var sid: PSID?
        var isDefault: WindowsBool = false
        guard GetSecurityDescriptorOwner(descriptor, &sid, &isDefault), let sid else { return nil }
        return text(of: sid)
    }

    private static func admits(only user: String, _ descriptor: PSECURITY_DESCRIPTOR) -> Bool {
        var isPresent: WindowsBool = false
        var isDefault: WindowsBool = false
        var list: PACL?
        guard GetSecurityDescriptorDacl(descriptor, &isPresent, &list, &isDefault), isPresent.boolValue,
              let list, let offset = MemoryLayout<ACCESS_ALLOWED_ACE>.offset(of: \.SidStart) else { return false }
        for index in 0..<DWORD(list.pointee.AceCount) {
            var entry: LPVOID?
            guard GetAce(list, index, &entry), let entry,
                  Int32(entry.assumingMemoryBound(to: ACE_HEADER.self).pointee.AceType) == ACCESS_ALLOWED_ACE_TYPE,
                  text(of: entry + offset) == user else { return false }
        }
        return true
    }

    private static func text(of sid: PSID) -> String? {
        var text: LPWSTR?
        guard ConvertSidToStringSidW(sid, &text), let text else { return nil }
        defer { LocalFree(UnsafeMutableRawPointer(text)) }
        return String(decodingCString: text, as: UTF16.self)
    }

    private struct Security {
        let user: String
        private let descriptor: PSECURITY_DESCRIPTOR

        init(inherited: Bool) throws {
            guard let user = WindowsNamedPipe.currentUserSID() else { throw failure("security") }
            var descriptor: PSECURITY_DESCRIPTOR?
            let rule = "O:\(user)D:P(A;\(inherited ? "OICI" : "");FA;;;\(user))"
            let isMade = rule.withCString(encodedAs: UTF16.self) {
                ConvertStringSecurityDescriptorToSecurityDescriptorW($0, 1, &descriptor, nil)
            }
            guard isMade, let descriptor else { throw failure("security") }
            self.user = user
            self.descriptor = descriptor
        }

        func free() {
            LocalFree(descriptor)
        }

        private var attributes: SECURITY_ATTRIBUTES {
            SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size), lpSecurityDescriptor: descriptor,
                                bInheritHandle: false)
        }

        func makeFolder(_ path: String) -> Bool {
            var attributes = attributes
            return path.withCString(encodedAs: UTF16.self) { CreateDirectoryW($0, &attributes) }
        }

        func makeFile(_ path: String) -> HANDLE? {
            var attributes = attributes
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_WRITE), 0, &attributes, DWORD(CREATE_NEW), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
            return handle == INVALID_HANDLE_VALUE ? nil : handle
        }

        func protect(_ path: String) {
            _ = path.withCString(encodedAs: UTF16.self) {
                SetFileSecurityW($0, DWORD(DACL_SECURITY_INFORMATION) | 0x8000_0000, descriptor)
            }
        }
    }
}
#endif
