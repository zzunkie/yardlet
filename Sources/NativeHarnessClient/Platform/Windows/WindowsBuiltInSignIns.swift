import Foundation

enum WindowsBuiltInSignIns {
    static let fileName = "YardletSignIns.json"

    static func read(besides executable: URL? = Bundle.main.executableURL) -> [String: Any]? {
        guard let file = executable?.deletingLastPathComponent().appending(path: fileName),
              let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
