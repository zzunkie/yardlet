import Darwin
import Foundation

extension ClaudeConversationCatalog {
    static let yardletEntrypoint = "native-harness-client"

    struct RunningProcess {
        let pid: pid_t
        let sessionID: String
        let started: Int
        let isYardletLeftover: Bool
        let host: Host?
    }

    struct Host: Equatable {
        let pid: pid_t
        let started: Int
    }

    private struct Adoption {
        let isAdopted: Bool
        let host: Host?
    }

    private static func adoption(of info: kinfo_proc) -> Adoption {
        let parent = info.kp_eproc.e_ppid
        if parent == 1 { return Adoption(isAdopted: true, host: nil) }
        guard parent > 1, let host = processInfo(parent), host.kp_eproc.e_ppid == 1,
              executable(of: parent)?.lastPathComponent == URL(filePath: AgentLaunch.helperPath).lastPathComponent
        else { return Adoption(isAdopted: false, host: nil) }
        return Adoption(isAdopted: true, host: Host(pid: parent, started: Int(host.kp_proc.p_starttime.tv_sec)))
    }

    private static func executable(of pid: pid_t) -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return URL(filePath: String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    static func runningSessionIDs(configDirectory: URL, excludingProcessesOf owner: pid_t = getpid()) -> Set<String> {
        Set(runningProcesses(configDirectory: configDirectory)
            .filter { !$0.isYardletLeftover && !isDescendant($0.pid, of: owner) }
            .map(\.sessionID))
    }

    static func runningProcesses(configDirectory: URL) -> [RunningProcess] {
        let folder = configDirectory.appending(path: "sessions", directoryHint: .isDirectory).resolvingSymlinksInPath()
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { file -> RunningProcess? in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file), data.count < 65_536,
                  let value = try? JSONDecoder().decode(JSONValue.self, from: data),
                  let number = value["pid"]?.doubleValue, number > 1, number < Double(Int32.max),
                  let session = value["sessionId"]?.stringValue,
                  let info = processInfo(pid_t(number)) else { return nil }
            let started = Int(info.kp_proc.p_starttime.tv_sec)
            if let recorded = value["procStart"]?.stringValue.flatMap(recordedStart), abs(recorded - started) > 1 {
                return nil
            }
            var adopted = Adoption(isAdopted: false, host: nil)
            if value["entrypoint"]?.stringValue == yardletEntrypoint { adopted = adoption(of: info) }
            return RunningProcess(pid: pid_t(number), sessionID: session.lowercased(), started: started,
                                  isYardletLeftover: adopted.isAdopted, host: adopted.host)
        }
    }

    @discardableResult
    static func endYardletLeftovers(holding sessionID: String, configDirectory: URL,
                                    grace: Duration = .seconds(5)) -> [pid_t] {
        let leftovers = runningProcesses(configDirectory: configDirectory)
            .filter { $0.isYardletLeftover && $0.sessionID == sessionID.lowercased() }
        guard !leftovers.isEmpty else { return [] }
        func isRunning(_ leftover: RunningProcess) -> Bool {
            guard let info = processInfo(leftover.pid),
                  Int(info.kp_proc.p_starttime.tv_sec) == leftover.started else { return false }
            let adopted = adoption(of: info)
            return adopted.isAdopted && (adopted.host == nil || adopted.host == leftover.host)
        }
        func isAlive(_ host: Host) -> Bool {
            guard let info = processInfo(host.pid) else { return false }
            return Int(info.kp_proc.p_starttime.tv_sec) == host.started && info.kp_eproc.e_ppid == 1
        }
        func isIdle(_ host: Host) -> Bool {
            guard isAlive(host) else { return false }
            var children = [pid_t](repeating: 0, count: 64)
            return children.withUnsafeMutableBytes { proc_listchildpids(host.pid, $0.baseAddress, Int32($0.count)) } == 0
        }
        for leftover in leftovers { _ = kill(leftover.pid, SIGTERM) }
        let deadline = ContinuousClock.now + grace
        while ContinuousClock.now < deadline, leftovers.contains(where: isRunning) {
            usleep(20_000)
        }
        for leftover in leftovers where isRunning(leftover) {
            NativeProcessTree.terminate(rootPID: leftover.pid)
        }
        let hosts = leftovers.compactMap(\.host)
        let hostDeadline = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < hostDeadline, hosts.contains(where: isAlive) {
            usleep(20_000)
        }
        for host in hosts where isIdle(host) {
            _ = kill(host.pid, SIGKILL)
        }
        return leftovers.map(\.pid)
    }

    static func isDescendant(_ pid: pid_t, of owner: pid_t) -> Bool {
        var current = pid
        for _ in 0..<16 {
            guard let parent = processInfo(current)?.kp_eproc.e_ppid else { return false }
            if parent == owner { return true }
            guard parent > 1, parent != current else { return false }
            current = parent
        }
        return false
    }

    private static func processInfo(_ pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_stat != SZOMB else { return nil }
        return info
    }

    static func recordedStart(_ text: String) -> Int? {
        let parts = text.split(separator: " ")
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let clock = parts.count == 5 ? parts[3].split(separator: ":").compactMap { Int32($0) } : []
        guard clock.count == 3, let month = months.firstIndex(of: String(parts[1])),
              let day = Int32(parts[2]), let year = Int32(parts[4]) else { return nil }
        var time = tm()
        time.tm_year = year - 1900
        time.tm_mon = Int32(month)
        time.tm_mday = day
        time.tm_hour = clock[0]
        time.tm_min = clock[1]
        time.tm_sec = clock[2]
        return Int(timegm(&time))
    }
}
