#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

struct ScopedFiles {
    let root: URL
    func open(_ path: [String], directory: Bool) -> Int32 {
        guard path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else { return -1 }
        var fd = openRoot(root.path)
        guard fd >= 0 else { return -1 }
        for (index, component) in path.enumerated() {
            let isDirectory = directory || index < path.count - 1
            let next = openat(fd, component, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
                | (isDirectory ? O_DIRECTORY : 0))
            close(fd)
            guard next >= 0 else { return -1 }
            fd = next
        }
        return fd
    }
    func isDirectory(_ path: [String]) -> Bool {
        let fd = open(path, directory: true)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }
    func isRegularFile(_ path: [String]) -> Bool {
        let fd = open(path, directory: false)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var value = stat()
        return fstat(fd, &value) == 0 && value.st_mode & S_IFMT == S_IFREG
    }
    func isAbsent(_ path: [String]) -> Bool {
        for (index, name) in path.enumerated() {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return false }
            let folder = open(Array(path.prefix(index)), directory: true)
            guard folder >= 0 else { return false }
            defer { close(folder) }
            var value = stat()
            if fstatat(folder, name, &value, AT_SYMLINK_NOFOLLOW) != 0 { return errno == ENOENT }
        }
        return false
    }
    func directories(_ path: [String], limit: Int) throws -> [String] {
        try names(path, limit: limit).filter { isDirectory(path + [$0]) }
    }
    func names(_ path: [String], limit: Int) throws -> [String] {
        let fd = open(path, directory: true)
        guard fd >= 0 else { return [] }
        guard let directory = fdopendir(fd) else { close(fd); return [] }
        defer { closedir(directory) }
        var result: [String] = []
        while let entry = readdir(directory) {
            let capacity = MemoryLayout.size(ofValue: entry.pointee.d_name)
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            result.append(name)
            guard result.count <= limit else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
            }
        }
        return result
    }
    func createPrivateFile(_ path: [String]) -> Bool {
        guard let name = path.last, path.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else {
            return false
        }
        var fd = openRoot(root.path)
        guard fd >= 0 else { return false }
        let folders = Array(path.dropLast())
        for (index, component) in folders.enumerated() {
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            var next = openat(fd, component, flags)
            if next < 0, errno == ENOENT, index == folders.count - 1 {
                if mkdirat(fd, component, 0o700) != 0, errno != EEXIST { close(fd); return false }
                next = openat(fd, component, flags)
            }
            close(fd)
            guard next >= 0 else { return false }
            fd = next
        }
        let file = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        close(fd)
        guard file >= 0 else { return false }
        close(file)
        return true
    }
    func openRegularFile(_ path: [String]) -> OpenFile? {
        let fd = open(path, directory: false)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var value = stat()
        guard fstat(fd, &value) == 0, value.st_mode & S_IFMT == S_IFREG, value.st_size >= 0 else { return nil }
        return OpenFile(handle: handle, identity: .init(device: Int64(truncatingIfNeeded: value.st_dev),
                                                        inode: UInt64(value.st_ino)),
                        size: Int64(value.st_size))
    }
}

private func openRoot(_ path: String) -> Int32 {
    open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
}
