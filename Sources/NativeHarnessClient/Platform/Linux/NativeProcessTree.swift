import Foundation
import Glibc

enum NativeProcessTree {
    static func run(_ process: Process, asAgent: Bool = false) throws {
        try process.run()
    }

    static func interrupt(process: Process) {
        process.interrupt()
    }

    @discardableResult
    static func terminate(process: Process) -> Int32 {
        guard process.isRunning else { return process.terminationStatus }
        LinuxProcessTable.end(root: process.processIdentifier)
        let deadline = ContinuousClock.now + .seconds(2)
        while process.isRunning, ContinuousClock.now < deadline {
            usleep(10_000)
        }
        return process.isRunning ? -1 : process.terminationStatus
    }
}

enum LinuxProcessTable {
    struct Entry: Equatable {
        var pid: pid_t
        var parent: pid_t
        var group: pid_t
        var session: pid_t
    }

    static func end(root: pid_t) {
        guard root > 1, root != getpid() else { return }
        let ownGroup = getpgrp()
        let leadsGroup = getpgid(root) == root && root != ownGroup
        var emptyLooks = 0
        for _ in 0..<6 {
            let entries = snapshot()
            let pending = members(of: root, leadsGroup: leadsGroup, in: entries)
            emptyLooks = pending.isEmpty ? emptyLooks + 1 : 0
            if emptyLooks >= 2 { break }
            for pid in pending.reversed() { _ = kill(pid, SIGKILL) }
            usleep(10_000)
        }
        if leadsGroup { _ = killpg(root, SIGKILL) }
        _ = kill(root, SIGKILL)
    }

    static func members(of root: pid_t, leadsGroup: Bool, in entries: [Entry]) -> [pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        for entry in entries { children[entry.parent, default: []].append(entry.pid) }
        var found: [pid_t] = []
        var seen: Set<pid_t> = [root, getpid()]
        var pending = [root]
        while let parent = pending.popLast() {
            for child in children[parent] ?? [] where seen.insert(child).inserted {
                found.append(child)
                pending.append(child)
            }
        }
        if leadsGroup {
            for entry in entries where entry.group == root && seen.insert(entry.pid).inserted { found.append(entry.pid) }
        }
        return found
    }

    static func snapshot() -> [Entry] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { return [] }
        return names.compactMap { name in
            guard let pid = pid_t(name), pid > 0 else { return nil }
            return read(pid)
        }
    }

    static func read(_ pid: pid_t) -> Entry? {
        let descriptor = open("/proc/\(pid)/stat", O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var bytes = [UInt8](repeating: 0, count: 1024)
        let count = bytes.withUnsafeMutableBytes { Glibc.read(descriptor, $0.baseAddress, $0.count) }
        guard count > 0 else { return nil }
        return parse(String(decoding: bytes[..<count], as: UTF8.self))
    }

    static func parse(_ line: String) -> Entry? {
        guard let open = line.firstIndex(of: "("), let close = line.lastIndex(of: ")"),
              let pid = pid_t(line[..<open].trimmingCharacters(in: .whitespaces)) else { return nil }
        let fields = line[line.index(after: close)...].split(separator: " ")
        guard fields.count >= 4, let parent = pid_t(fields[1]), let group = pid_t(fields[2]),
              let session = pid_t(fields[3]) else { return nil }
        return Entry(pid: pid, parent: parent, group: group, session: session)
    }
}
