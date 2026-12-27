import Foundation
import WinSDK

struct LiveProcessTable: ProcessTableReading {
    struct Found: Equatable {
        let processID: Int32
        let parentID: Int32
        let start: Int64
    }

    static let ended: Int32 = 1

    var mayHoldLeftBehind: Bool { Self.holdsLeftBehind(NativeProcessTree.contained) }

    static func holdsLeftBehind(_ contained: [Int32: [Int32]]) -> Bool {
        contained.contains { root, members in !members.isEmpty && !members.contains(root) }
    }

    func entries() -> [ProcessTableEntry] {
        ListeningPorts.shared.forget()
        guard let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0), snapshot != INVALID_HANDLE_VALUE else {
            return []
        }
        defer { CloseHandle(snapshot) }
        var found: [Found] = []
        var process = PROCESSENTRY32W()
        process.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var isMore = Process32FirstW(snapshot, &process)
        while isMore {
            let id = Int32(bitPattern: process.th32ProcessID)
            if id > 0, let start = Self.open(id, DWORD(PROCESS_QUERY_LIMITED_INFORMATION), { Self.times(of: $0)?.start }) {
                found.append(Found(processID: id, parentID: Int32(bitPattern: process.th32ParentProcessID), start: start))
            }
            isMore = Process32NextW(snapshot, &process)
        }
        return Self.entries(found, contained: NativeProcessTree.contained)
    }

    static func entries(_ found: [Found], contained: [Int32: [Int32]]) -> [ProcessTableEntry] {
        let starts = Dictionary(found.map { ($0.processID, $0.start) }, uniquingKeysWith: { first, _ in first })
        var roots: [Int32: Int32] = [:]
        for (root, members) in contained {
            for member in members where member != root { roots[member] = root }
        }
        return found.map { process in
            let parent: Int32 = if let start = starts[process.parentID], start <= process.start {
                process.parentID
            } else if let root = roots[process.processID] {
                starts[root] == nil ? ended : root
            } else {
                0
            }
            return ProcessTableEntry(processID: process.processID, parentID: parent, startMicroseconds: process.start)
        }
    }

    func usage(of processID: Int32) -> ProcessUsageReading? {
        Self.open(processID, DWORD(PROCESS_QUERY_LIMITED_INFORMATION)) { process in
            Self.times(of: process).map {
                ProcessUsageReading(cpuNanoseconds: $0.cpu, memoryBytes: Self.memory(of: process))
            }
        }
    }

    func listeningPorts(of processID: Int32) -> [Int] {
        ListeningPorts.shared.ports(of: processID)
    }

    func name(of processID: Int32) -> String? {
        Self.open(processID, DWORD(PROCESS_QUERY_LIMITED_INFORMATION)) { process in
            var path = [WCHAR](repeating: 0, count: 32_768)
            var length = DWORD(path.count)
            guard QueryFullProcessImageNameW(process, 0, &path, &length) else { return nil }
            return Self.name(ofExecutable: String(decoding: path.prefix(Int(length)), as: UTF16.self))
        }
    }

    static func name(ofExecutable path: String) -> String {
        let file = path.split(separator: "\\").last.map(String.init) ?? path
        return file.lowercased().hasSuffix(".exe") ? String(file.dropLast(4)) : file
    }

    func environment(_ names: Set<String>, of processID: Int32) -> [String: String] {
        guard !names.isEmpty else { return [:] }
        return Self.open(processID, DWORD(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ)) { process in
            Self.environmentBlock(of: process).map { Self.environment(names, in: $0) }
        } ?? [:]
    }

    static func environment(_ names: Set<String>, in block: [UInt16]) -> [String: String] {
        let wanted = Dictionary(names.map { ($0.uppercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var values: [String: String] = [:]
        for variable in block.split(separator: 0, omittingEmptySubsequences: false) {
            if variable.isEmpty { break }
            guard let equals = variable.dropFirst().firstIndex(of: UInt16(UInt8(ascii: "="))) else { continue }
            let name = String(decoding: variable[..<equals], as: UTF16.self).uppercased()
            if let name = wanted[name] { values[name] = String(decoding: variable[(equals + 1)...], as: UTF16.self) }
        }
        return values
    }

    private static func open<T>(_ processID: Int32, _ access: DWORD, _ read: (HANDLE) -> T?) -> T? {
        guard processID > 0, let process = OpenProcess(access, false, DWORD(bitPattern: processID)) else { return nil }
        defer { CloseHandle(process) }
        return read(process)
    }

    private static func times(of process: HANDLE) -> (start: Int64, cpu: UInt64)? {
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(process, &created, &exited, &kernel, &user) else { return nil }
        func ticks(_ time: FILETIME) -> UInt64 { UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime) }
        let windowsToUnix: Int64 = 116_444_736_000_000_000
        return ((Int64(ticks(created)) - windowsToUnix) / 10, (ticks(kernel) + ticks(user)) * 100)
    }

    private static func memory(of process: HANDLE) -> UInt64 {
        var counters = PROCESS_MEMORY_COUNTERS_EX2()
        func read(_ size: Int) -> Bool {
            withUnsafeMutablePointer(to: &counters) { pointer in
                pointer.withMemoryRebound(to: PROCESS_MEMORY_COUNTERS.self, capacity: 1) {
                    K32GetProcessMemoryInfo(process, $0, DWORD(size))
                }
            }
        }
        if read(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX2>.size) { return UInt64(counters.PrivateWorkingSetSize) }
        return read(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX>.size) ? UInt64(counters.PrivateUsage) : 0
    }

    private typealias QueryProcess = @convention(c) (HANDLE?, UInt32, UnsafeMutableRawPointer?, ULONG, UnsafeMutablePointer<ULONG>?) -> Int32

    private static let queryProcess: QueryProcess? = {
        guard let module = "ntdll.dll".withCString(encodedAs: UTF16.self, { GetModuleHandleW($0) }),
              let address = GetProcAddress(module, "NtQueryInformationProcess") else { return nil }
        return unsafeBitCast(address, to: QueryProcess.self)
    }()

    private static func environmentBlock(of process: HANDLE) -> [UInt16]? {
        let pebInInformation = 1, parametersInPEB: UInt = 0x20, environmentInParameters: UInt = 0x80, sizeInParameters: UInt = 0x3F0
        var information = [UInt](repeating: 0, count: 6)
        let size = ULONG(information.count * MemoryLayout<UInt>.size)
        guard let queryProcess, queryProcess(process, 0, &information, size, nil) >= 0, information[pebInInformation] != 0,
              let parameters = word(at: information[pebInInformation] + parametersInPEB, in: process), parameters != 0,
              let environment = word(at: parameters + environmentInParameters, in: process), environment != 0,
              let bytes = word(at: parameters + sizeInParameters, in: process), (2...(1 << 20)).contains(bytes) else { return nil }
        var block = [UInt16](repeating: 0, count: Int(bytes) / 2)
        let isRead = block.withUnsafeMutableBytes { read($0, at: environment, in: process) }
        return isRead ? block : nil
    }

    private static func word(at address: UInt, in process: HANDLE) -> UInt? {
        var value: UInt = 0
        return withUnsafeMutableBytes(of: &value) { read($0, at: address, in: process) } ? value : nil
    }

    private static func read(_ buffer: UnsafeMutableRawBufferPointer, at address: UInt, in process: HANDLE) -> Bool {
        var count: SIZE_T = 0
        return ReadProcessMemory(process, UnsafeRawPointer(bitPattern: address), buffer.baseAddress, SIZE_T(buffer.count), &count)
            && Int(count) == buffer.count
    }
}

private final class ListeningPorts: @unchecked Sendable {
    static let shared = ListeningPorts()
    private static let lifetime: TimeInterval = 1

    private let lock = NSLock()
    private var ports: [Int32: [Int]] = [:]
    private var readAt = -TimeInterval.infinity

    func ports(of processID: Int32) -> [Int] {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            if now - readAt > Self.lifetime {
                ports = Self.read()
                readAt = now
            }
            return ports[processID] ?? []
        }
    }

    func forget() {
        lock.withLock { readAt = -TimeInterval.infinity }
    }

    private static func read() -> [Int32: [Int]] {
        var found: [Int32: [Int]] = [:]
        func add(_ port: DWORD, _ owner: DWORD) {
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: port))), owner = Int32(bitPattern: owner)
            if port > 0, found[owner]?.contains(port) != true { found[owner, default: []].append(port) }
        }
        for row in rows(AF_INET, of: MIB_TCPROW_OWNER_PID.self) {
            let host = UInt32(bigEndian: row.dwLocalAddr)
            if host == 0 || host >> 24 == 127 { add(row.dwLocalPort, row.dwOwningPid) }
        }
        for row in rows(AF_INET6, of: MIB_TCP6ROW_OWNER_PID.self) {
            let host = withUnsafeBytes(of: row.ucLocalAddr) { Array($0) }
            if host.dropLast().allSatisfy({ $0 == 0 }), host.last == 0 || host.last == 1 { add(row.dwLocalPort, row.dwOwningPid) }
        }
        return found
    }

    private static func rows<Row>(_ family: Int32, of: Row.Type) -> [Row] {
        var size: DWORD = 0
        _ = GetExtendedTcpTable(nil, &size, false, ULONG(family), TCP_TABLE_OWNER_PID_LISTENER, 0)
        for _ in 0..<4 where size > 0 {
            size += 1024
            var buffer = [UInt8](repeating: 0, count: Int(size))
            guard GetExtendedTcpTable(&buffer, &size, false, ULONG(family), TCP_TABLE_OWNER_PID_LISTENER, 0) == NO_ERROR else { continue }
            return buffer.withUnsafeBytes { bytes in
                let first = MemoryLayout<DWORD>.size, stride = MemoryLayout<Row>.stride
                let count = min(Int(bytes.loadUnaligned(as: DWORD.self)), (bytes.count - first) / stride)
                return (0..<count).map { bytes.loadUnaligned(fromByteOffset: first + $0 * stride, as: Row.self) }
            }
        }
        return []
    }
}
