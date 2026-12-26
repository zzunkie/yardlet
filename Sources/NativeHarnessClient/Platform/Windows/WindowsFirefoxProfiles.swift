import Foundation

extension BrowserLoginImport {
    static let firefox = Browser(name: "Firefox", folder: "Mozilla/Firefox", kind: .firefox, bundleID: "Mozilla.Firefox")
    private static let storeFolder = "Packages/Mozilla.Firefox_n80bbvh6b1yt2/LocalCache/Roaming"

    static func findOnThisPC(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Found {
        func folder(_ name: String) -> URL? {
            environment[name].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
        }
        let places = if let made = folder("YARDLET_QA_FIREFOX") { [made] } else {
            [folder("APPDATA"), folder("LOCALAPPDATA")?.appending(path: storeFolder, directoryHint: .isDirectory)].compactMap(\.self)
        }
        return Found(choices: places.flatMap { find(in: $0, browsers: [firefox]).choices })
    }
}
