import Foundation
import WinSDK

final class WindowsConsoleTree: @unchecked Sendable {
    struct Member: Equatable {
        var parent: Int32?
        var hasOwnWindows: Bool
    }

    private let job: HANDLE

    init?(holding process: HANDLE) {
        guard let job = CreateJobObjectW(nil, nil) else { return nil }
        guard AssignProcessToJobObject(job, process) else {
            CloseHandle(job)
            return nil
        }
        self.job = job
    }

    deinit { CloseHandle(job) }

    func end(_ code: UINT) {
        for _ in 0..<3 {
            let own = Self.withoutWindows(WindowsProcessAncestry.members(processes()))
            guard !own.isEmpty else { return }
            for process in own { end(process, code) }
        }
    }

    static func withoutWindows(_ members: [Int32: Member]) -> [Int32] {
        members.keys.filter { process in
            var current: Int32? = process
            for _ in 0...members.count {
                guard let id = current, let member = members[id] else { return true }
                if member.hasOwnWindows { return false }
                current = member.parent
            }
            return true
        }.sorted()
    }

    private func end(_ process: Int32, _ code: UINT) {
        let access = DWORD(PROCESS_TERMINATE) | DWORD(PROCESS_QUERY_LIMITED_INFORMATION)
        guard let handle = OpenProcess(access, false, DWORD(bitPattern: process)) else { return }
        defer { CloseHandle(handle) }
        var isOwn = WindowsBool(false)
        guard IsProcessInJob(handle, job, &isOwn), isOwn.boolValue else { return }
        TerminateProcess(handle, code)
    }

    private func processes() -> [Int32] {
        let listed = MemoryLayout<DWORD>.stride, first = 2 * listed, stride = MemoryLayout<ULONG_PTR>.stride, capacity = 1_024
        var buffer = [UInt8](repeating: 0, count: first + capacity * stride)
        let isWhole = QueryInformationJobObject(job, JobObjectBasicProcessIdList, &buffer, DWORD(buffer.count), nil)
        guard isWhole || GetLastError() == DWORD(ERROR_MORE_DATA) else { return [] }
        return buffer.withUnsafeBytes { bytes in
            (0..<min(Int(bytes.loadUnaligned(fromByteOffset: listed, as: DWORD.self)), capacity)).map {
                Int32(truncatingIfNeeded: bytes.loadUnaligned(fromByteOffset: first + $0 * stride, as: ULONG_PTR.self))
            }
        }
    }
}
