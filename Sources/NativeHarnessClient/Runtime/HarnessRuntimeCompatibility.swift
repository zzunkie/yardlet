import Dispatch
import Foundation

enum HarnessRuntimeVersionRule: Equatable, Sendable {
    case exact(String)
    case prefix(String)

    func accepts(_ version: String) -> Bool {
        switch self {
        case let .exact(expected):
            version == expected
        case let .prefix(prefix):
            version.hasPrefix(prefix)
        }
    }
}

struct HarnessRuntimeVersion: Equatable, Sendable {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: String?

    init?(_ text: String) {
        let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        guard core.count == 3,
              let major = Int(core[0]),
              let minor = Int(core[1]),
              let patch = Int(core[2])
        else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = parts.count == 2 ? String(parts[1]) : nil
    }

    func isAtLeast(_ other: HarnessRuntimeVersion) -> Bool {
        (major, minor, patch) >= (other.major, other.minor, other.patch)
    }
}

protocol HarnessRuntimeCompatibility: Sendable {
    var minimum: String { get }
    var verified: [HarnessRuntimeVersionRule] { get }
    func version(from output: String) -> String?
}

extension HarnessRuntimeCompatibility {
    func accepts(versionOutput: String) -> Bool {
        guard let version = version(from: versionOutput),
              let parsed = HarnessRuntimeVersion(version),
              let floor = HarnessRuntimeVersion(minimum)
        else { return false }
        return parsed.isAtLeast(floor)
    }

    func isVerified(versionOutput: String) -> Bool {
        guard let version = version(from: versionOutput) else { return false }
        return verified.contains { $0.accepts(version) }
    }

    func readVersionOutput(executableURL: URL) throws -> String {
        try HarnessRuntimeVersionProbe.output(executableURL: executableURL)
    }
}

enum HarnessRuntimeVersionProbe {
    static func outputInBackground(executableURL: URL, inheritsAppEnvironment: Bool = false) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try output(executableURL: executableURL, inheritsAppEnvironment: inheritsAppEnvironment)
                })
            }
        }
    }

    static func output(executableURL: URL, inheritsAppEnvironment: Bool = false, limit: Duration = .seconds(60)) throws -> String {
        let process = Process()
        let pipe = Pipe.childOutput()
        process.executableURL = executableURL
        process.arguments = ["--version"]
        if !inheritsAppEnvironment {
            process.environment = RuntimeProcessEnvironment.values(executableURL: executableURL)
        }
        process.standardOutput = pipe
        process.standardError = pipe
        let exit = try ProcessExit(running: process, asAgent: true)
        let reading = PipeOutput(reading: pipe.fileHandleForReading, until: exit)
        guard exit.waitBlockingThread(timeout: limit) else {
            NativeProcessTree.terminate(process: process)
            throw HarnessAdapterError.processExited(code: -1, message: L10n.string("Timed out"))
        }
        let output = String(decoding: reading.wholeBlockingThread(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard exit.status == 0 else {
            throw HarnessAdapterError.processExited(
                code: exit.status,
                message: output
            )
        }
        return output
    }
}
