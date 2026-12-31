import Foundation

enum WindowsLeftMailFiles {
    static let age: TimeInterval = 3 * 24 * 3600
    private static let startPause: Duration = .seconds(60)
    private static let pause: Duration = .seconds(24 * 3600)

    static func removeDaily(in temporary: URL = FileManager.default.temporaryDirectory) {
        guard !QABackground.isOn else { return }
        let startedAt = Date()
        Task.detached(priority: .background) {
            try? await Task.sleep(for: startPause)
            while !Task.isCancelled {
                WindowsLeftTemporaryItems.remove(in: temporary, startedAt: startedAt)
                if let data = try? WindowsDataFolder.url() { remove(in: temporary, unlessNamedIn: data) }
                for folder in await WindowsAgentToolService.shared.takeUnneededUploads() {
                    try? FileManager.default.removeItem(at: folder)
                }
                try? await Task.sleep(for: pause)
            }
        }
    }

    @discardableResult
    static func remove(in temporary: URL, unlessNamedIn data: URL, now: Date = Date()) -> [String] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: temporary.nativePath)) ?? [])
            .filter(MailAttachmentDownload.isFolderName)
        guard !names.isEmpty, let words = try? unsentWords(in: data) else { return [] }
        return names.filter { name in
            !words.contains(name.suffix(36).lowercased())
                && WindowsOldTemporary.removeFolder(temporary.appending(path: name, directoryHint: .isDirectory),
                                                    holding: 1, untouchedSince: now - age)
        }
    }

    private static func unsentWords(in data: URL) throws -> String {
        StateFileWriter.shared.flush()
        var words = ""
        for name in ["drafts/drafts.json", "drafts/mail.json", "schedules.json"] {
            let file = data.appending(path: name)
            for copy in StateFile.copiesAside(of: file) {
                words += try StateFile.data(copy).map { String(decoding: $0, as: UTF8.self) + "\n" } ?? ""
            }
            guard let saved = try StateFile.data(file) else { continue }
            _ = try JSONSerialization.jsonObject(with: saved, options: .fragmentsAllowed)
            words += String(decoding: saved, as: UTF8.self) + "\n"
        }
        let preferences = data.appending(path: WindowsPreferences.fileName).appendingPathExtension("plist")
        if let saved = try StateFile.data(preferences) {
            words += self.words(of: try PropertyListSerialization.propertyList(from: saved, format: nil))
        }
        return words.lowercased()
    }

    private static func words(of value: Any) -> String {
        switch value {
        case let text as String: text + "\n"
        case let data as Data: String(decoding: data, as: UTF8.self) + "\n"
        case let list as [Any]: list.map(words).joined()
        case let values as [String: Any]: values.values.map(words).joined()
        default: ""
        }
    }
}
