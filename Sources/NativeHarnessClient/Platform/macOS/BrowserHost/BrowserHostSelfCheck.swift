import Foundation

@MainActor
enum BrowserHostSelfCheck {
    static let argument = "--check-browser-host"

    static func runIfRequested(arguments: [String] = CommandLine.arguments) {
        guard arguments.dropFirst().contains(argument) else { return }
        exit(run(timeout: 60))
    }

    private static func run(timeout: TimeInterval) -> Int32 {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "Yardlet-Browser-Host-Check", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: root)
        let paths = BrowserHostPaths(root: root, downloads: root.appending(path: "Downloads", directoryHint: .isDirectory))
        setenv("YARDLET_BROWSER_KEYCHAIN", "mock", 1)
        let host: CEFBrowserHostProcess
        do {
            host = try CEFBrowserHostProcess(paths: paths)
        } catch {
            report("the browser host could not start: \(error.localizedDescription)", log: paths.log)
            return 1
        }
        var engine: String?
        var failure: String?
        host.eventHandler = { event in
            guard engine == nil, failure == nil else { return }
            switch event {
            case .ready(_, let name, _): engine = name
            case .failed(let message, _, _): failure = "the browser host failed: \(message)"
            case .terminated(let reason): failure = "the browser host ended with \(reason)"
            default: break
            }
        }
        let deadline = Date.now.addingTimeInterval(timeout)
        while engine == nil, failure == nil, Date.now < deadline {
            _ = RunLoop.main.run(mode: .default, before: min(deadline, Date.now.addingTimeInterval(0.25)))
        }
        host.eventHandler = nil
        host.send(.shutdown)
        if !host.waitUntilExit(timeout: .seconds(10)) {
            host.kill()
            _ = host.waitUntilExit(timeout: .seconds(5))
        }
        if let engine {
            print("The browser host started from Yardlet and is ready (\(engine)).")
            return 0
        }
        report(failure ?? "the browser host was not ready within \(Int(timeout)) seconds", log: paths.log)
        return 1
    }

    private static func report(_ reason: String, log: URL) {
        var text = "Yardlet: \(reason)\n"
        if let data = try? Data(contentsOf: log), !data.isEmpty {
            text += "host.log:\n" + String(decoding: data.suffix(16_000), as: UTF8.self) + "\n"
        }
        FileHandle.standardError.write(Data(text.utf8))
    }
}
