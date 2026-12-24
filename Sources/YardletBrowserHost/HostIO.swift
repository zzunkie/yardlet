import Darwin
import Foundation
import Security

func acceptsCommandSource() -> Bool {
    var own: SecCode?
    var staticCode: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopySelf([], &own) == errSecSuccess, let own,
          SecCodeCopyStaticCode(own, [], &staticCode) == errSecSuccess, let staticCode,
          SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let signing = info as? [String: Any] else { return false }
    guard let team = signing[kSecCodeInfoTeamIdentifier as String] as? String else { return true }
    guard let properties = signing[kSecCodeInfoPList as String] as? [String: Any],
          let identifier = properties["YardletCommandSourceIdentifier"] as? String else { return false }
    var sourcePID: pid_t = 0
    var pidLength = socklen_t(MemoryLayout.size(ofValue: sourcePID))
    var token = audit_token_t()
    var length = socklen_t(MemoryLayout.size(ofValue: token))
    var peer: SecCode?
    var requirement: SecRequirement?
    let expected = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    guard getsockopt(STDIN_FILENO, SOL_LOCAL, LOCAL_PEERPID, &sourcePID, &pidLength) == 0, sourcePID == getppid(),
          getsockopt(STDIN_FILENO, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
          SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: withUnsafeBytes(of: &token) { Data($0) }] as CFDictionary,
                                         [], &peer) == errSecSuccess, let peer,
          SecRequirementCreateWithString(expected as CFString, [], &requirement) == errSecSuccess, let requirement
    else { return false }
    return SecCodeCheckValidity(peer, [], requirement) == errSecSuccess
}

extension FixedWidthInteger {
    init(saturating value: Double) {
        let whole = value.rounded(.towardZero)
        self = Self(exactly: whole) ?? (whole > 0 ? .max : whole < 0 ? .min : 0)
    }
}

struct HostArguments {
    var surfacePortName = ""
    var surfaceToken: [UInt8] = []
    var rootCachePath = ""
    var profilePath = ""
    var downloadsPath = ""
    var locale = "en-US"
    var acceptLanguages = "en-US,en"
    var acceleratedPaint = true
    var frameRate: Int32 = 60
    var accessibilityRecordPath = ""
    var browserLimit: Int32 = 0
    var unpaintedShows = 0

    static func parse(_ arguments: [String] = CommandLine.arguments,
                      environment: [String: String] = ProcessInfo.processInfo.environment) -> HostArguments {
        var result = HostArguments()
        result.surfacePortName = environment["YARDLET_BROWSER_HOST_PORT"] ?? ""
        result.surfaceToken = Self.bytes(fromHex: environment["YARDLET_BROWSER_HOST_TOKEN"] ?? "")
        var index = 1
        while index < arguments.count {
            let name = arguments[index]
            let value = index + 1 < arguments.count ? arguments[index + 1] : ""
            switch name {
            case "--root-cache": result.rootCachePath = value; index += 1
            case "--profile": result.profilePath = value; index += 1
            case "--downloads": result.downloadsPath = value; index += 1
            case "--locale": result.locale = value; index += 1
            case "--accept-languages": result.acceptLanguages = value; index += 1
            case "--paint": result.acceleratedPaint = value != "software"; index += 1
            case "--frame-rate": result.frameRate = Int32(value) ?? 60; index += 1
#if DEBUG
            case "--accessibility-record": result.accessibilityRecordPath = value; index += 1
            case "--browser-limit": result.browserLimit = Int32(value) ?? 0; index += 1
            case "--unpainted-shows": result.unpaintedShows = Int(value) ?? 0; index += 1
#endif
            default: break
            }
            index += 1
        }
        return result
    }

    private static func bytes(fromHex hex: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex), next > index {
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return [] }
            bytes.append(byte)
            index = next
        }
        return bytes
    }
}

struct HostBundleLayout {
    let hostBundle: URL
    let frameworksDirectory: URL

    init(bundle: Bundle = .main) {
        hostBundle = bundle.bundleURL
        frameworksDirectory = hostBundle.appending(path: "Contents/Frameworks", directoryHint: .isDirectory)
    }

    var cefFramework: URL {
        frameworksDirectory.appending(path: "Chromium Embedded Framework.framework", directoryHint: .isDirectory)
    }
    var cefBinary: URL { cefFramework.appending(path: "Chromium Embedded Framework") }
    var helperExecutable: URL {
        frameworksDirectory.appending(path: "Yardlet Helper.app/Contents/MacOS/Yardlet Helper")
    }
}

final class EventOutput: @unchecked Sendable {
    static let maximumMessageLength = 64 * 1024 * 1024
    private let descriptor: Int32
    private let lock = NSLock()

    init() {
        descriptor = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
    }

    @discardableResult
    func write(_ event: [String: Any]) -> Int {
        guard let body = try? JSONSerialization.data(withJSONObject: event) else { return 0 }
        guard body.count <= Self.maximumMessageLength else {
            HostLog.write("event not sent: \(event.keys.sorted().joined(separator: ",")) is \(body.count) bytes")
            return 0
        }
        var length = UInt32(body.count).bigEndian
        var data = Data(bytes: &length, count: 4)
        data.append(body)
        lock.lock()
        defer { lock.unlock() }
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written <= 0 {
                    if errno == EINTR { continue }
                    return
                }
                offset += written
            }
        }
        return body.count
    }
}

enum CommandReader {
    static func start(onCommand: @escaping @Sendable (Data) -> Void, onEnd: @escaping @Sendable () -> Void) {
        let thread = Thread {
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = read(STDIN_FILENO, &chunk, chunk.count)
                if count < 0, errno == EINTR { continue }
                if count <= 0 { break }
                buffer.append(chunk, count: count)
                while buffer.count >= 4 {
                    let start = buffer.startIndex
                    let length = buffer[start..<start + 4].reduce(0) { ($0 << 8) | Int($1) }
                    guard buffer.count >= 4 + length else { break }
                    let message = Data(buffer[start + 4..<start + 4 + length])
                    buffer.removeSubrange(start..<start + 4 + length)
                    onCommand(message)
                }
            }
            onEnd()
        }
        thread.name = "Yardlet browser host commands"
        thread.start()
    }
}

enum TerminationSignal {
    static func start(_ onSignal: @escaping @Sendable () -> Void) -> DispatchSourceSignal {
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: DispatchQueue(label: "Yardlet browser host termination"))
        source.setEventHandler(handler: onSignal)
        source.resume()
        return source
    }
}

enum MainRunLoop {
    static func perform(_ block: @escaping @MainActor () -> Void) {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated { block() } }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    @MainActor
    @discardableResult
    static func after(_ seconds: TimeInterval, repeats: Bool = false, _ block: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: repeats) { _ in MainActor.assumeIsolated { block() } }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

enum HostLog {
    static func write(_ line: String) {
        var now = timeval()
        gettimeofday(&now, nil)
        var local = tm()
        var seconds = now.tv_sec
        localtime_r(&seconds, &local)
        let time = String(format: "[%02d%02d/%02d%02d%02d.%03d] ", local.tm_mon + 1, local.tm_mday, local.tm_hour,
                          local.tm_min, local.tm_sec, Int32(now.tv_usec / 1000))
        FileHandle.standardError.write(Data((time + line + "\n").utf8))
    }
}
