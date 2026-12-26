import Foundation

struct CLICommand: Equatable, Sendable {
    var executable: URL
    var arguments: [String]
    var environment: [String: String] = [:]
    var timeout: Duration
    var standardInput: Data? = nil
    var asAgent = false
}

struct CLICommandResult: Equatable, Sendable {
    var exitCode: Int32
    var stdout: String
    var stderr: String

    var succeeded: Bool { exitCode == 0 }

    var failureSummary: String {
        let text = [stderr, stdout].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
        let line = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return line.isEmpty ? L10n.format("exit code %lld", Int64(exitCode)) : String(line.prefix(160))
    }
}

protocol CLICommandRunning: Sendable {
    func run(_ command: CLICommand) async -> CLICommandResult
}

enum CLILatest: Equatable, Sendable {
    case unknown
    case upToDate
    case available(String)
    case failed(String)
}

enum CLIVersion {
    static func parse(_ output: String) -> String? {
        guard let range = output.range(of: #"[0-9]+(\.[0-9]+)+(-[0-9A-Za-z][0-9A-Za-z.\-]*)?"#,
                                       options: .regularExpression) else { return nil }
        return String(output[range])
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func split(_ text: String) -> ([Int], String?) {
            let parts = text.split(separator: "-", maxSplits: 1).map(String.init)
            return ((parts.first ?? "").split(separator: ".").map { Int($0) ?? 0 }, parts.count > 1 ? parts[1] : nil)
        }
        let (a, aTag) = split(candidate)
        let (b, bTag) = split(current)
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left != right { return left > right }
        }
        switch (aTag, bTag) {
        case (nil, .some): return true
        case let (.some(left), .some(right)): return left.compare(right, options: .numeric) == .orderedDescending
        default: return false
        }
    }
}

struct CLIUpdatePlan: Equatable, Sendable {
    let harness: HarnessKind
    let launcher: URL
    let method: CLIInstallMethod
    let retention: CLIPreviousVersionRetention

    static let versionTimeout: Duration = .seconds(20)
    static let checkTimeout: Duration = .seconds(120)
    static let updateTimeout: Duration = .seconds(900)

    init(harness: HarnessKind, launcher: URL, method: CLIInstallMethod) {
        self.harness = harness
        self.launcher = launcher
        self.method = method
        let resolved = launcher.standardizedFileURL.resolvingSymlinksInPath()
        switch method {
        case let .npmGlobal(_, _, directory) where ExecutableLookup.current.isBatchFile(launcher):
            retention = .yardletCopyOfShim(shim: launcher.standardizedFileURL, package: directory)
        case .homebrewFormula:
            retention = .installerKeepsEarlierVersions
        case let .homebrewCask(_, _, directory), let .npmGlobal(_, _, directory):
            retention = .yardletCopy(root: directory, executable: CLIInstallDetector.executable(resolved, inside: directory))
        case let .selfUpdater(updater):
            retention = updater.retention
        case .appBundled, .manual:
            retention = .none
        }
    }

    var versionCommand: CLICommand {
        CLICommand(executable: launcher, arguments: ["--version"], timeout: Self.versionTimeout, asAgent: true)
    }

    func checkCommands(environment: [String: String] = ProcessInfo.processInfo.environment) -> [CLICommand] {
        func brewCommands(_ brew: URL, _ kind: String, _ name: String) -> [CLICommand] {
            let refresh = environment["HOMEBREW_NO_AUTO_UPDATE"].map { !$0.isEmpty } == true ? [] : [
                CLICommand(executable: brew, arguments: ["update", "--auto-update", "--quiet"],
                           environment: Self.homebrewEnvironment, timeout: Self.checkTimeout)
            ]
            return refresh + [CLICommand(executable: brew, arguments: ["outdated", "--json=v2", kind, name],
                                         environment: Self.homebrewEnvironment, timeout: Self.checkTimeout)]
        }
        switch method {
        case let .homebrewFormula(name, brew): return brewCommands(brew, "--formula", name)
        case let .homebrewCask(token, brew, _): return brewCommands(brew, "--cask", token)
        case let .npmGlobal(package, npm, _):
            return [CLICommand(executable: npm, arguments: ["view", package, "version", "--json"], timeout: Self.checkTimeout)]
        case let .selfUpdater(updater):
            return updater.checkArguments.map {
                [CLICommand(executable: launcher, arguments: $0, timeout: Self.checkTimeout, asAgent: true)]
            } ?? []
        case .appBundled, .manual:
            return []
        }
    }

    var updateCommand: CLICommand? {
        switch method {
        case let .homebrewFormula(name, brew):
            return CLICommand(executable: brew, arguments: ["upgrade", "--formula", name],
                environment: Self.homebrewEnvironment.merging(["HOMEBREW_NO_INSTALL_CLEANUP": "1"]) { _, new in new },
                timeout: Self.updateTimeout)
        case let .homebrewCask(token, brew, _):
            return CLICommand(executable: brew, arguments: ["upgrade", "--cask", token],
                environment: Self.homebrewEnvironment, timeout: Self.updateTimeout)
        case let .npmGlobal(package, npm, _):
            var folder: [String] = []
            if case let .yardletCopyOfShim(shim, _) = retention {
                folder = ["--prefix", ExecutableLookup.current.nativePath(shim.deletingLastPathComponent())]
            }
            return CLICommand(executable: npm, arguments: ["install", "--global"] + folder + ["\(package)@latest"],
                timeout: Self.updateTimeout)
        case let .selfUpdater(updater):
            return CLICommand(executable: launcher, arguments: updater.updateArguments, timeout: Self.updateTimeout, asAgent: true)
        case .appBundled, .manual:
            return nil
        }
    }

    var programsReplaced: [URL] {
        let folder: URL
        switch (method, retention) {
        case let (_, .yardletCopyOfShim(_, package)): folder = package
        case (.selfUpdater(let updater), .yardletCopy(let root, _)) where updater.kind != .claudeNative: return [root]
        default: return []
        }
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        return (files?.compactMap { $0 as? URL } ?? []).filter { $0.pathExtension.lowercased() == "exe" }
    }

    private static let homebrewEnvironment = ["HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_EMOJI": "1"]

    func latest(from result: CLICommandResult, installed: String?) -> CLILatest {
        let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        switch method {
        case .homebrewFormula, .homebrewCask:
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(output.utf8)),
                  value["formulae"] != nil || value["casks"] != nil else {
                return .failed(result.succeeded ? L10n.string("Homebrew's answer could not be read") : result.failureSummary)
            }
            let rows = (value["formulae"]?.arrayValue ?? []) + (value["casks"]?.arrayValue ?? [])
            guard let row = rows.first else { return .upToDate }
            guard let current = row["current_version"]?.stringValue, !current.isEmpty else { return .upToDate }
            return .available(current)
        case .npmGlobal:
            guard result.succeeded else { return .failed(result.failureSummary) }
            let text = (try? JSONDecoder().decode(String.self, from: Data(output.utf8))) ?? output
            guard let newest = CLIVersion.parse(text) else { return .failed(L10n.string("npm's answer could not be read")) }
            guard let installed else { return .available(newest) }
            return CLIVersion.isNewer(newest, than: installed) ? .available(newest) : .upToDate
        case .selfUpdater:
            guard result.succeeded else { return .failed(result.failureSummary) }
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(output.utf8)) else { return .unknown }
            if let error = value["error"]?.stringValue, !error.isEmpty { return .failed(error) }
            guard let newest = value["latestVersion"]?.stringValue.flatMap(CLIVersion.parse) else { return .unknown }
            if value["updateAvailable"]?.boolValue == false { return .upToDate }
            if let installed, !CLIVersion.isNewer(newest, than: installed) { return .upToDate }
            return .available(newest)
        case .appBundled, .manual:
            return result.succeeded ? .unknown : .failed(result.failureSummary)
        }
    }
}

enum CLIUpdateSkipReason: Equatable, Sendable {
    case autoUpdateOff
    case notUpdatable
    case cannotVerify
    case cannotKeepPrevious
    case upToDate
    case failedBefore
    case checkFailed
}

enum CLIUpdateDecision: Equatable, Sendable {
    case update
    case waitForIdle
    case skip(CLIUpdateSkipReason)

    static func decide(
        autoUpdate: Bool,
        plan: CLIUpdatePlan,
        canVerify: Bool,
        latest: CLILatest?,
        failedVersion: String?,
        isBusy: Bool
    ) -> CLIUpdateDecision {
        guard autoUpdate else { return .skip(.autoUpdateOff) }
        guard plan.method.canUpdate, plan.updateCommand != nil else { return .skip(.notUpdatable) }
        guard canVerify else { return .skip(.cannotVerify) }
        guard plan.retention != .none else { return .skip(.cannotKeepPrevious) }
        switch latest {
        case .upToDate?: return .skip(.upToDate)
        case .failed?: return .skip(.checkFailed)
        case let .available(version)? where version == failedVersion: return .skip(.failedBefore)
        case .available?, .unknown?, nil: break
        }
        return isBusy ? .waitForIdle : .update
    }
}

enum CLIUpdateSchedule {
    static let launchDelay: TimeInterval = 60
    static let checkInterval: TimeInterval = 6 * 60 * 60
    static let waitingRetryInterval: TimeInterval = 10 * 60

    enum Pass: Equatable, Sendable {
        case checkAll
        case retryWaiting
    }

    static func next(lastCheckAll: Date?, hasWaiting: Bool, now: Date, launchedAt: Date? = nil) -> (at: Date, pass: Pass) {
        guard let lastCheckAll else {
            return (max(now, launchedAt.map { $0.addingTimeInterval(launchDelay) } ?? now), .checkAll)
        }
        let due = lastCheckAll.addingTimeInterval(checkInterval)
        let retry = now.addingTimeInterval(waitingRetryInterval)
        if hasWaiting, retry < due { return (retry, .retryWaiting) }
        return (max(due, now), .checkAll)
    }
}
