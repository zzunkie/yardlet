import Foundation

enum WindowsCodeFont {
    static let standardFamilies = families(
        file: Bundle.module.url(forResource: "CascadiaMono", withExtension: "ttf"), program: Bundle.main.executableURL)

    static func families(file: URL?, program: URL?) -> String {
        guard let file, let program else { return "Consolas" }
        let folder = program.standardizedFileURL.deletingLastPathComponent().pathComponents
        let parts = file.standardizedFileURL.pathComponents
        guard parts.count > folder.count, zip(folder, parts).allSatisfy({ $0.caseInsensitiveCompare($1) == .orderedSame }) else {
            return "Consolas"
        }
        return "ms-appx:///\(parts.dropFirst(folder.count).joined(separator: "/"))#Cascadia Mono, Consolas"
    }
}
