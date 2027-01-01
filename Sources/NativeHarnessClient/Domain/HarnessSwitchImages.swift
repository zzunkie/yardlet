import Foundation
import YardletRemote

enum HarnessSwitchImages {
    static let longestLook: Duration = .seconds(2)

    static func toAttach(_ paths: [String]) -> [URL] {
        paths.filter(mayGo).map(place)
    }

    static func mayGo(_ path: String) -> Bool {
        let url = place(path)
        return !DiskLook.isQuick(url) || isReadable(url)
    }

    static func inReach(_ paths: [String], isQuick: @Sendable (URL) -> Bool = { DiskLook.isQuick($0) },
                        look: @escaping @Sendable (URL) -> Bool = { isReadable($0) },
                        within limit: Duration = longestLook) async -> [String] {
        let away = paths.filter { !isQuick(place($0)) }
        guard !away.isEmpty else { return paths }
        let missing = await withTaskGroup(of: String?.self) { group in
            for path in Set(away) {
                group.addTask { await answers(place(path), look, within: limit) ? nil : path }
            }
            return await group.reduce(into: Set<String>()) { missing, path in if let path { missing.insert(path) } }
        }
        return paths.filter { !missing.contains($0) }
    }

    private static func place(_ path: String) -> URL { URL(filePath: path, directoryHint: .notDirectory) }

    private static func isReadable(_ place: URL) -> Bool {
        (try? place.fileValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && FileManager.default.isReadableFile(atPath: place.nativePath)
    }

    private static func answers(_ place: URL, _ look: @escaping @Sendable (URL) -> Bool, within limit: Duration) async -> Bool {
        let (answers, give) = AsyncStream.makeStream(of: Bool.self)
        Task {
            give.yield(await DiskLook.wait(at: place) { look(place) })
            give.finish()
        }
        Task {
            try? await Task.sleep(for: limit)
            give.yield(false)
            give.finish()
        }
        for await answer in answers { return answer }
        return false
    }
}
