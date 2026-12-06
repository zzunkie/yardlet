import Darwin
import Foundation

enum BrowserProfileFolderUse {
    nonisolated static func keys(of folders: [String: URL], openInTreeOf root: pid_t) -> Set<String> {
        let prefixes = folders.mapValues { realPath(of: $0.deletingLastPathComponent()) + "/" + $0.lastPathComponent + "/" }
        var open: Set<String> = []
        for process in [root] + NativeProcessTree.descendantProcessIDs(of: root) {
            guard let paths = openFiles(of: process) else {
                if kill(process, 0) == 0 || errno != ESRCH { return Set(folders.keys) }
                continue
            }
            for path in paths {
                for (key, prefix) in prefixes where path.hasPrefix(prefix) { open.insert(key) }
            }
        }
        return open
    }

    private static func realPath(of url: URL) -> String {
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return url.path(percentEncoded: false) }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func openFiles(of process: pid_t) -> [String]? {
        let needed = proc_pidinfo(process, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let read = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(process, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard read > 0 else { return nil }
        var paths: [String] = []
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        for descriptor in descriptors.prefix(Int(read) / stride) where descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            guard proc_pidfdinfo(process, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
            paths.append(withUnsafeBytes(of: info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
        return paths
    }
}
