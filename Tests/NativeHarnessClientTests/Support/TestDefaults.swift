import Foundation

func testDefaultsSuite(_ label: String) -> String {
    TestDefaultsFolder.url.appending(path: "\(label).\(UUID().uuidString)").path(percentEncoded: false)
}

private enum TestDefaultsFolder {
    static let url: URL = {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-test-defaults-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: TestDefaultsFolder.url) }
        return url
    }()
}
