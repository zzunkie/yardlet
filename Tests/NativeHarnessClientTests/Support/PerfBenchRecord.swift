import Foundation

enum PerfBenchRecord {
    static func write(_ name: String, _ metrics: [String: Double]) {
        guard let path = ProcessInfo.processInfo.environment["NHC_PERF_BENCH_OUTPUT"], !path.isEmpty,
              var line = try? JSONSerialization.data(withJSONObject: ["name": name, "metrics": metrics],
                                                     options: [.sortedKeys]) else { return }
        line.append(10)
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }
}
