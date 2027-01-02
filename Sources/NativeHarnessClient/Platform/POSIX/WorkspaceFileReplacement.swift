import Crypto
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

enum WorkspaceFileReplacement {
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func replace(path: String, in root: URL, with data: Data, expectedDigest: String, maximumBytes: Int,
                        authorize: () throws -> Void = {}) throws {
        var parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw WorkspaceFileError.notWritable }
        defer { close(parent) }
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last else { throw WorkspaceFileError.notWritable }
        for part in parts.dropLast() {
            let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw WorkspaceFileError.notWritable }
            close(parent); parent = next
        }
        let source = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else { throw WorkspaceFileError.notWritable }
        let handle = FileHandle(fileDescriptor: source, closeOnDealloc: true)
        var original = stat()
        guard fstat(source, &original) == 0, original.st_mode & S_IFMT == S_IFREG else { throw WorkspaceFileError.notAFile }
        guard digest(try handle.read(upToCount: maximumBytes + 1) ?? Data()) == expectedDigest else { throw WorkspaceFileError.changedOnDisk }
        let temporary = ".yardlet-save-\(UUID().uuidString)"
        let output = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, original.st_mode & 0o777)
        guard output >= 0 else { throw WorkspaceFileError.notWritable }
        defer { close(output); unlinkat(parent, temporary, 0) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = write(output, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard written > 0 else { throw WorkspaceFileError.notWritable }
                offset += written
            }
        }
        guard keepMetadata(of: source, original, on: output), fsync(output) == 0 else { throw WorkspaceFileError.notWritable }
        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_ino == original.st_ino, current.st_dev == original.st_dev else { throw WorkspaceFileError.changedOnDisk }
        try handle.seek(toOffset: 0)
        guard digest(try handle.read(upToCount: maximumBytes + 1) ?? Data()) == expectedDigest else { throw WorkspaceFileError.changedOnDisk }
        try Task.checkCancellation()
        try authorize()
        guard renameat(parent, temporary, parent, name) == 0 else { throw WorkspaceFileError.notWritable }
    }

    static func create(path: String, in root: URL, with data: Data, maximumBytes: Int) throws {
        guard data.count <= maximumBytes else { throw WorkspaceFileError.tooLarge }
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else {
            throw WorkspaceFileError.outsideWorkspace
        }
        var parent = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else {
            throw errno == ELOOP ? WorkspaceFileError.outsideWorkspace : WorkspaceFileError.notWritable
        }
        defer { close(parent) }
        for part in parts.dropLast() {
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            var next = openat(parent, part, flags)
            if next < 0, errno == ENOENT {
                if mkdirat(parent, part, 0o755) != 0, errno != EEXIST {
                    throw WorkspaceFileError.notWritable
                }
                next = openat(parent, part, flags)
            }
            guard next >= 0 else {
                throw errno == ELOOP ? WorkspaceFileError.outsideWorkspace : WorkspaceFileError.notWritable
            }
            close(parent)
            parent = next
        }
        let output = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard output >= 0 else {
            let failure = errno
            if failure == EEXIST {
                var existing = stat()
                if fstatat(parent, name, &existing, AT_SYMLINK_NOFOLLOW) == 0,
                   existing.st_mode & S_IFMT == S_IFLNK {
                    throw WorkspaceFileError.outsideWorkspace
                }
                throw WorkspaceFileError.changedOnDisk
            }
            if failure == ELOOP { throw WorkspaceFileError.outsideWorkspace }
            throw WorkspaceFileError.notWritable
        }
        var committed = false
        defer {
            close(output)
            if !committed { unlinkat(parent, name, 0) }
        }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = write(output, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard written > 0 else { throw WorkspaceFileError.notWritable }
                offset += written
            }
        }
        guard fsync(output) == 0 else { throw WorkspaceFileError.notWritable }
        committed = true
    }

    private static func keepMetadata(of source: Int32, _ original: stat, on output: Int32) -> Bool {
        #if canImport(Darwin)
        guard fcopyfile(source, output, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0, futimens(output, nil) == 0 else {
            return false
        }
        var attributes = attrlist()
        attributes.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var created = original.st_birthtimespec
        _ = fsetattrlist(output, &attributes, &created, MemoryLayout<timespec>.size, 0)
        return true
        #else
        fchmod(output, original.st_mode & 0o777) == 0
        #endif
    }
}
