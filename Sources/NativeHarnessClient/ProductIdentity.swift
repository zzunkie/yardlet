import Foundation

enum YardletProduct {
    static let name = "Yardlet"
    static let bundleIdentifier = "com.zzunkie.yardlet"
    static let applicationSupportDirectoryName = "Yardlet"
    static let storageDirectoryName = ".yardlet"
    static let helpURL = URL(string: "https://github.com/zzunkie/yardlet#readme")!
    static let phoneAppURL = URL(string: "https://yardlet.app/#phone")!

    static func storageRootURL(
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) throws -> URL {
        let destination = homeURL.appending(
            path: storageDirectoryName,
            directoryHint: .isDirectory
        )
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destination.path(percentEncoded: false))
        return destination
    }
}

extension UserDefaults {
    nonisolated(unsafe) static let yardlet: UserDefaults = {
        guard NSClassFromString("XCTestCase") != nil else {
#if os(Windows)
            return WindowsPreferences.live()
#else
            return .standard
#endif
        }
        try? FileManager.default.createDirectory(at: TestProcessPreferences.folder, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: TestProcessPreferences.folder) }
        return UserDefaults(suiteName: TestProcessPreferences.folder.appending(path: "yardlet").path(percentEncoded: false))!
    }()
}

private enum TestProcessPreferences {
    static let folder = FileManager.default.temporaryDirectory
        .appending(path: "yardlet-preferences-\(UUID().uuidString)", directoryHint: .isDirectory)
}
