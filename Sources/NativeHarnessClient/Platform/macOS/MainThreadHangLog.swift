import Darwin
import Foundation
import Synchronization

enum MainThreadHangLog {
    static let defaultsKey = "Yardlet.debug.hangLog"

    static var isEnabled: Bool {
        #if DEBUG
        if PerfBenchFixture.isRequested, let override = PerfBenchFixture.hangLogOverride { return override }
        #endif
        return UserDefaults.yardlet.object(forKey: defaultsKey) as? Bool ?? true
    }

    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Logs/Yardlet", directoryHint: .isDirectory)
            .appending(path: "hangs.log")
    }

    static let maximumFileSize = 4_000_000

    static let previousFileCount = 4

    @MainActor private static var watchdog: MainThreadWatchdog?

    @MainActor
    static func start() {
        guard watchdog == nil, isEnabled, NSClassFromString("XCTestCase") == nil else { return }
        let url = fileURL
        let watchdog = MainThreadWatchdog { hang in append(hang.description, to: url) }
        watchdog.start()
        self.watchdog = watchdog
    }

    static func append(_ entry: String, to url: URL) {
        let manager = FileManager.default
        let path = url.path(percentEncoded: false)
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? manager.attributesOfItem(atPath: path))?[.size] as? Int, size > maximumFileSize {
            let previous = { (number: Int) in url.deletingLastPathComponent().appending(path: "hangs.\(number).log") }
            try? manager.removeItem(at: previous(previousFileCount))
            for number in stride(from: previousFileCount - 1, through: 1, by: -1) {
                try? manager.moveItem(at: previous(number), to: previous(number + 1))
            }
            try? manager.moveItem(at: url, to: previous(1))
        }
        if !manager.fileExists(atPath: path) { manager.createFile(atPath: path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(entry.utf8))
    }
}

struct MainThreadHang: Sendable {
    struct Sample: Sendable {
        let after: Duration
        let frames: [String]
        var omitted = 0

        var isWaitingForSheetAnimation: Bool {
            let kernel = frames.prefix { $0.hasPrefix("libsystem_kernel.dylib ") && $0.contains(" mach_msg") }
            guard !kernel.isEmpty else { return false }
            let rest = frames.dropFirst(kernel.count)
            guard let service = rest.first, service.hasPrefix("CoreFoundation "),
                  service.contains(" __CFRunLoopServiceMachPort + ") else { return false }
            let loop = rest.dropFirst().prefix {
                $0.hasPrefix("CoreFoundation ") && ($0.contains(" __CFRunLoopRun + ") ||
                    $0.contains(" _CFRunLoopRunSpecificWithOptions + ") || $0.contains(" CFRunLoopRunSpecific + "))
            }
            let callers = rest.dropFirst(1 + loop.count)
            guard !loop.isEmpty, let animation = callers.first, animation.hasPrefix("AppKit "),
                  animation.contains(" -[NSMoveHelper _doAnimation] + "),
                  let sheet = callers.dropFirst().first, sheet.hasPrefix("AppKit ") else { return false }
            return sheet.contains(" -[NSSheetMoveHelper openSheet] + ") || sheet.contains(" -[NSSheetMoveHelper closeSheet] + ")
        }
    }

    let began: Date
    let duration: Duration
    var isOngoing = false
    let samples: [Sample]

    var shouldReport: Bool {
        samples.isEmpty || isOngoing || !samples.allSatisfy(\.isWaitingForSheetAnimation)
    }

    var description: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let time = began.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current))
        let still = isOngoing ? " and still busy" : ""
        var text = "\(time) main thread busy \(duration.milliseconds) ms\(still) (Yardlet \(version) (\(build)))\n"
        for sample in samples {
            text += "  at \(sample.after.milliseconds) ms:\n"
            for (index, frame) in sample.frames.enumerated() {
                let inner = index < MainThreadWatchdog.innerFrames || sample.omitted == 0
                if !inner, index == MainThreadWatchdog.innerFrames {
                    text += "    ... \(sample.omitted) frames left out\n"
                }
                text += "    \(inner ? index : index + sample.omitted) \(frame)\n"
            }
        }
        return text
    }
}

private extension Duration {
    var milliseconds: Int64 { components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000 }
}

final class MainThreadWatchdog: @unchecked Sendable {
    private let threshold: Duration
    private let report: @Sendable (MainThreadHang) -> Void
    private let busySince = Atomic<UInt64>(0)
    private let period = Atomic<UInt64>(0)
    private let parked = Atomic<Bool>(false)
    private let wake = DispatchSemaphore(value: 0)
    private let hanging = Atomic<Bool>(false)
    private let hangEnded = Atomic<UInt64>(0)
    private let ended = DispatchSemaphore(value: 0)
    private let stopped = Atomic<Bool>(false)
    private var mainThread: thread_act_t = 0
    private var stackTop: UInt = 0
    private var stackBottom: UInt = 0
    private var observers: [CFRunLoopObserver] = []

    static let maximumFrames = 64
    static let innerFrames = 48
    private let resampleInterval: Duration
    private let maximumSamples: Int

    init(threshold: Duration = .milliseconds(250), resampleInterval: Duration = .seconds(1), maximumSamples: Int = 5,
         report: @escaping @Sendable (MainThreadHang) -> Void) {
        self.threshold = threshold
        self.resampleInterval = resampleInterval
        self.maximumSamples = maximumSamples
        self.report = report
    }

    @MainActor
    func start() {
        let main = pthread_self()
        mainThread = pthread_mach_thread_np(main)
        stackTop = UInt(bitPattern: pthread_get_stackaddr_np(main))
        stackBottom = stackTop - UInt(pthread_get_stacksize_np(main))
        beginBusyPeriod()
        let wakes = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault, CFRunLoopActivity([.entry, .afterWaiting, .exit]).rawValue, true, CFIndex.min
        ) { [unowned self] _, _ in beginBusyPeriod() }
        let sleeps = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max
        ) { [unowned self] _, _ in endBusyPeriod() }
        for observer in [wakes, sleeps].compactMap({ $0 }) {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            observers.append(observer)
        }
        let thread = Thread { [self] in watch() }
        thread.name = "Yardlet main thread watchdog"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    @MainActor
    func stop() {
        for observer in observers { CFRunLoopObserverInvalidate(observer) }
        observers.removeAll()
        stopped.store(true, ordering: .sequentiallyConsistent)
        wake.signal()
        ended.signal()
    }

    private func beginBusyPeriod() {
        let now = Self.now()
        noteBoundary(at: now)
        busySince.store(now, ordering: .sequentiallyConsistent)
        period.wrappingAdd(1, ordering: .sequentiallyConsistent)
        if parked.exchange(false, ordering: .sequentiallyConsistent) { wake.signal() }
    }

    private func endBusyPeriod() {
        noteBoundary(at: Self.now())
        busySince.store(0, ordering: .sequentiallyConsistent)
    }

    private func noteBoundary(at now: UInt64) {
        guard hanging.exchange(false, ordering: .sequentiallyConsistent) else { return }
        hangEnded.store(now, ordering: .sequentiallyConsistent)
        ended.signal()
    }

    private func watch() {
        let frames = UnsafeMutablePointer<UInt>.allocate(capacity: Self.maximumFrames)
        defer { frames.deallocate() }
        while !stopped.load(ordering: .sequentiallyConsistent) {
            let since = busySince.load(ordering: .sequentiallyConsistent)
            guard since != 0 else {
                parked.store(true, ordering: .sequentiallyConsistent)
                if busySince.load(ordering: .sequentiallyConsistent) == 0
                    || !parked.exchange(false, ordering: .sequentiallyConsistent) {
                    wake.wait()
                }
                continue
            }
            let current = period.load(ordering: .sequentiallyConsistent)
            let due = since &+ UInt64(threshold.nanoseconds)
            let now = Self.now()
            if now < due {
                Self.sleep(nanoseconds: due - now)
                continue
            }
            hanging.store(true, ordering: .sequentiallyConsistent)
            guard period.load(ordering: .sequentiallyConsistent) == current,
                  busySince.load(ordering: .sequentiallyConsistent) == since else {
                if !hanging.exchange(false, ordering: .sequentiallyConsistent) { ended.wait() }
                continue
            }
            record(busySince: since, frames: frames)
        }
    }

    private func record(busySince since: UInt64, frames: UnsafeMutablePointer<UInt>) {
        var samples: [MainThreadHang.Sample] = []
        var hasEnded = false
        while !hasEnded, samples.count < maximumSamples {
            let (count, depth) = sampleMainThread(into: frames)
            let omitted = depth - count
            if omitted > 0 {
                let outer = UnsafeMutableBufferPointer(rebasing: UnsafeMutableBufferPointer(
                    start: frames, count: Self.maximumFrames)[Self.innerFrames...])
                let start = (depth - Self.innerFrames) % outer.count
                let ordered = Array(outer[start...]) + Array(outer[..<start])
                for (index, frame) in ordered.enumerated() { outer[index] = frame }
            }
            samples.append(MainThreadHang.Sample(
                after: .nanoseconds(Int64(Self.now() &- since)),
                frames: (0..<count).map { Self.describe(frames[$0], returnAddress: $0 > 0) },
                omitted: omitted
            ))
            hasEnded = ended.wait(timeout: .now() + .nanoseconds(Int(resampleInterval.nanoseconds))) == .success
        }
        let reports = !stopped.load(ordering: .sequentiallyConsistent) && !Self.isBeingDebugged
        let elapsed = (hasEnded ? hangEnded.load(ordering: .sequentiallyConsistent) : Self.now()) &- since
        let began = Date(timeIntervalSinceNow: -Double(Self.now() &- since) / 1e9)
        if reports {
            let hang = MainThreadHang(began: began, duration: .nanoseconds(Int64(elapsed)), isOngoing: !hasEnded, samples: samples)
            if hang.shouldReport { report(hang) }
        }
        if !hasEnded { ended.wait() }
    }

    private func sampleMainThread(into frames: UnsafeMutablePointer<UInt>) -> (count: Int, depth: Int) {
        #if arch(arm64)
        guard thread_suspend(mainThread) == KERN_SUCCESS else { return (0, 0) }
        defer { thread_resume(mainThread) }
        var state = arm_thread_state64_t()
        var stateCount = mach_msg_type_number_t(
            MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let read = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(stateCount)) {
                thread_get_state(mainThread, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &stateCount)
            }
        }
        guard read == KERN_SUCCESS else { return (0, 0) }
        var depth = 0
        Self.keep(Self.stripped(UInt(state.__pc)), in: frames, depth: &depth)
        var framePointer = UInt(state.__fp)
        let linkRegister = Self.stripped(UInt(state.__lr))
        var first = true
        while framePointer >= stackBottom, framePointer + 16 <= stackTop,
              framePointer % 8 == 0, let record = UnsafePointer<UInt>(bitPattern: framePointer) {
            let previous = record[0]
            let returnAddress = Self.stripped(record[1])
            guard returnAddress != 0 else { break }
            if first, linkRegister != 0, linkRegister != returnAddress { Self.keep(linkRegister, in: frames, depth: &depth) }
            first = false
            Self.keep(returnAddress, in: frames, depth: &depth)
            guard previous > framePointer else { break }
            framePointer = previous
        }
        return (min(depth, Self.maximumFrames), depth)
        #else
        return (0, 0)
        #endif
    }

    private static func keep(_ frame: UInt, in frames: UnsafeMutablePointer<UInt>, depth: inout Int) {
        let outer = maximumFrames - innerFrames
        frames[depth < maximumFrames ? depth : innerFrames + (depth - innerFrames) % outer] = frame
        depth += 1
    }

    private static func stripped(_ address: UInt) -> UInt {
        address & 0x0000_7FFF_FFFF_FFFF
    }

    private static func describe(_ address: UInt, returnAddress: Bool) -> String {
        let lookup = returnAddress && address > 0 ? address - 1 : address
        var info = Dl_info()
        guard let pointer = UnsafeRawPointer(bitPattern: lookup), dladdr(pointer, &info) != 0 else {
            return "? 0x\(String(address, radix: 16))"
        }
        let image = info.dli_fname.map { URL(filePath: String(cString: $0)).lastPathComponent } ?? "?"
        let base = UInt(bitPattern: info.dli_fbase)
        guard let name = info.dli_sname else {
            return "\(image) 0x\(String(address, radix: 16)) \(image) + \(address &- base)"
        }
        let symbol = demangled(name) ?? String(cString: name)
        return "\(image) 0x\(String(address, radix: 16)) \(symbol) + \(address &- UInt(bitPattern: info.dli_saddr))"
    }

    private static func demangled(_ name: UnsafePointer<CChar>) -> String? {
        guard let result = swift_demangle(name, strlen(name), nil, nil, 0) else { return nil }
        defer { free(result) }
        return String(cString: result)
    }

    private static var isBeingDebugged: Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return false }
        return info.kp_proc.p_flag & P_TRACED != 0
    }

    private static func now() -> UInt64 {
        clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    }

    private static func sleep(nanoseconds: UInt64) {
        var time = timespec(tv_sec: Int(nanoseconds / 1_000_000_000), tv_nsec: Int(nanoseconds % 1_000_000_000))
        var remaining = timespec()
        while nanosleep(&time, &remaining) == -1, errno == EINTR { time = remaining }
    }
}

private extension Duration {
    var nanoseconds: Int64 { components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000 }
}

@_silgen_name("swift_demangle")
private func swift_demangle(
    _ mangledName: UnsafePointer<CChar>?, _ mangledNameLength: Int,
    _ outputBuffer: UnsafeMutablePointer<CChar>?, _ outputBufferSize: UnsafeMutablePointer<Int>?,
    _ flags: UInt32
) -> UnsafeMutablePointer<CChar>?
