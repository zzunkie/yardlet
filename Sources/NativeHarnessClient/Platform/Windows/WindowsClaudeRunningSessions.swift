import Foundation
import WinSDK

extension ClaudeConversationCatalog {
    struct RunningProcess: Equatable {
        let processID: Int32
        let sessionID: String
    }

    static func runningSessionIDs(configDirectory: URL,
                                  excludingProcessesOf owner: Int32 = Int32(bitPattern: GetCurrentProcessId())) -> Set<String> {
        let running = runningProcesses(configDirectory: configDirectory)
        guard !running.isEmpty else { return [] }
        let table = LiveProcessTable().entries()
        return Set(running.filter { !isDescendant($0.processID, of: owner, in: table) }.map(\.sessionID))
    }

    @discardableResult
    static func endYardletLeftovers(holding sessionID: String, configDirectory: URL) -> [Int32] { [] }

    static func runningProcesses(configDirectory: URL) -> [RunningProcess] {
        let folder = configDirectory.appending(path: "sessions", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file in
            guard file.pathExtension == "json", let data = try? Data(contentsOf: file), data.count < 65_536,
                  let value = try? JSONDecoder().decode(JSONValue.self, from: data),
                  value["pidDomain"]?.stringValue.map({ $0.hasPrefix("win32") }) ?? true,
                  let number = value["pid"]?.doubleValue, number > 1, number < Double(Int32.max),
                  let session = value["sessionId"]?.stringValue, let started = startTicks(of: Int32(number)) else { return nil }
            if let recorded = value["procStart"]?.stringValue.flatMap(Int64.init), abs(recorded - started) > 10_000_000 {
                return nil
            }
            return RunningProcess(processID: Int32(number), sessionID: session.lowercased())
        }
    }

    static func startTicks(of processID: Int32) -> Int64? {
        let access = DWORD(PROCESS_QUERY_LIMITED_INFORMATION) | DWORD(bitPattern: SYNCHRONIZE)
        guard processID > 0, let process = OpenProcess(access, false, DWORD(bitPattern: processID)) else { return nil }
        defer { CloseHandle(process) }
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT),
              GetProcessTimes(process, &created, &exited, &kernel, &user) else { return nil }
        return Int64(created.dwHighDateTime) << 32 | Int64(created.dwLowDateTime)
    }

    static func isDescendant(_ processID: Int32, of owner: Int32, in table: [ProcessTableEntry]) -> Bool {
        let parents = Dictionary(table.map { ($0.processID, $0.parentID) }, uniquingKeysWith: { first, _ in first })
        var current = processID
        for _ in 0..<16 {
            guard let parent = parents[current] else { return false }
            if parent == owner { return true }
            guard parent > 1, parent != current else { return false }
            current = parent
        }
        return false
    }
}
