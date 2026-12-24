import Foundation
import Synchronization
#if os(Windows)
import WinSDK
#endif

enum DiskLook {
    private static let looksAtOnce = 4
    private static let queues = Mutex<[String: OperationQueue]>([:])

    static func isQuick(_ place: URL) -> Bool { isQuick(PathRules.current.path(of: place)) }

    static func isQuick(_ path: String) -> Bool {
#if os(Windows)
        guard !PathRules.current.isNetworkOrDevice(path) else { return false }
        guard let drive = root(of: path) else { return true }
        return drive == systemDrive || answersAtOnce(drive)
#else
        true
#endif
    }

    static func answer<Answer: Sendable>(at place: URL, isolation: isolated (any Actor)? = #isolation,
                                         _ look: @escaping @Sendable () -> Answer) async -> Answer {
        guard !isQuick(place) else { return look() }
        return await wait(at: place, look)
    }

    static func wait<Answer: Sendable>(at place: URL, isolation: isolated (any Actor)? = #isolation,
                                       _ look: @escaping @Sendable () -> Answer) async -> Answer {
        let queue = queue(for: root(of: PathRules.current.path(of: place)) ?? "")
        return await withCheckedContinuation { continuation in
            queue.addOperation { continuation.resume(returning: look()) }
        }
    }

    static func holdsFolder(_ folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.nativePath, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func root(of path: String) -> String? {
        let rules = PathRules.current
        let names = rules.names(path).filter { !$0.isEmpty }
        if rules.isNetworkOrDevice(path) { return "//" + names.prefix(2).joined(separator: "/").uppercased() }
        guard rules.isWindows, let first = names.first, first.count == 2, first.hasSuffix(":") else { return nil }
        return first.uppercased()
    }

    private static func queue(for root: String) -> OperationQueue {
        queues.withLock { queues in
            if let known = queues[root] { return known }
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = looksAtOnce
            queue.qualityOfService = .userInitiated
            queues[root] = queue
            return queue
        }
    }
}

#if os(Windows)
extension DiskLook {
    private static let systemDrive = ProcessInfo.processInfo.environment["SystemDrive"]?.uppercased() ?? "C:"
    private static let secondsRemembered = Duration.seconds(1)
    private static let disks = Mutex<[String: (isQuick: Bool, asOf: ContinuousClock.Instant)]>([:])

    private static func answersAtOnce(_ drive: String) -> Bool {
        if let known = disks.withLock({ $0[drive] }), known.asOf.duration(to: .now) < secondsRemembered { return known.isQuick }
        let isQuick = switch Int32("\(drive)\\".withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) }) {
        case DRIVE_NO_ROOT_DIR: true
        case DRIVE_FIXED, DRIVE_REMOVABLE, DRIVE_RAMDISK: isAwake(drive)
        default: false
        }
        disks.withLock { $0[drive] = (isQuick, .now) }
        return isQuick
    }

    private static func isAwake(_ drive: String) -> Bool {
        let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE)
        let disk = "\\\\.\\\(drive)".withCString(encodedAs: UTF16.self) {
            CreateFileW($0, 0, share, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let disk, disk != INVALID_HANDLE_VALUE else { return true }
        defer { CloseHandle(disk) }
        var isOn: WindowsBool = true
        return !GetDevicePowerState(disk, &isOn) || isOn.boolValue
    }
}
#endif
