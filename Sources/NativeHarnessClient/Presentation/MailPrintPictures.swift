import Foundation

enum MailPrintPictures {
    typealias Fetch = @Sendable (URL) async -> Data?

    static let parallel = 6
    static let time: Duration = .seconds(15)

    static func load(_ wanted: [String], fetch: @escaping Fetch) async -> [String: String] {
        guard !wanted.isEmpty else { return [:] }
        return await withTaskGroup(of: (written: String, picture: String?)?.self) { group in
            var rest = wanted[...], loaded: [String: String] = [:], running = 0
            group.addTask {
                try? await Task.sleep(for: time)
                return nil
            }
            while running > 0 || !rest.isEmpty {
                while running < parallel, let written = rest.popFirst() {
                    running += 1
                    group.addTask {
                        guard let url = MailPrintDocument.address(written), let data = await fetch(url) else { return (written, nil) }
                        return (written, MailPrintDocument.dataURI(data))
                    }
                }
                guard let answer = await group.next(), let answer else { break }
                running -= 1
                loaded[answer.written] = answer.picture
            }
            group.cancelAll()
            return loaded
        }
    }
}
