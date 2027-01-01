import Foundation
import YardletRemote

struct FoldersReadLast: Sendable {
    private var folders: Set<String> = []
    private var home: String?

    init(in root: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment, rules: PathRules = .current) {
        guard rules == .windows else { return }
        let lookup = ExecutableLookup.windows(), place = rules.nativePath(of: root.standardizedFileURL)
        let home = rules.withoutTrailingSlash(home.nativePath)
        let system = ["SystemRoot", "ProgramData", "ProgramFiles", "ProgramFiles(x86)", "ProgramW6432"]
            .compactMap { lookup.value(of: $0, in: environment) } + [home + "\\AppData"]
        folders = Set(system.filter { rules.isStrictlyInside($0, folder: place) }.map(Self.key))
        if rules.isInside(home, folder: place) { self.home = Self.key(home) }
    }

    func contains(_ folder: URL) -> Bool {
        guard !folders.isEmpty || home != nil else { return false }
        let path = Self.key(folder.nativePath)
        if folders.contains(path) { return true }
        guard let home, folder.lastPathComponent.hasPrefix(".") else { return false }
        return path == home + "\\" + folder.lastPathComponent.lowercased()
    }

    private static func key(_ path: String) -> String { PathRules.windows.withoutTrailingSlash(path).lowercased() }
}
