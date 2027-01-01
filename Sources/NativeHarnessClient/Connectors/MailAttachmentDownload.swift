import Foundation
import YardletAgentTools
import YardletRemote

enum MailAttachmentDownload {
    static let maximumBytes = 25 * 1024 * 1024
    static let shortName = 100
    static let largestBytes = 150 * 1024 * 1024
    private static let folderPrefix = "yardlet-mail-"

    static func folderName(taskID: UUID, id: UUID = UUID()) -> String { "\(folderPrefix)\(taskID.uuidString)-\(id.uuidString)" }

    static func isFolderName(_ name: String) -> Bool {
        guard name.hasPrefix(folderPrefix) else { return false }
        let ids = name.dropFirst(folderPrefix.count)
        guard let task = UUID(uuidString: String(ids.prefix(36))), let id = UUID(uuidString: String(ids.suffix(36))) else {
            return false
        }
        return name == folderName(taskID: task, id: id)
    }

    static func safeName(_ filename: String, longest: Int = RemoteFileDownload.maxNameBytes) -> String {
        let leaf = filename.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? ""
        let cleaned = leaf.components(separatedBy: CharacterSet(charactersIn: ":*?\"<>|")).joined(separator: "_")
        var name = RemoteFileDownload.safeName(cleaned, longest: longest).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if name.isEmpty { name = "attachment" }
        if PathRules.isReadAsAnotherNameOnWindows(name) { name = "attachment-" + name }
        return name
    }

    static func mark(_ url: URL) {
        #if os(Windows)
        DownloadMark.set(on: url)
        #elseif os(macOS)
        var values = URLResourceValues()
        values.quarantineProperties = ["LSQuarantineType": "LSQuarantineTypeOtherDownload", "LSQuarantineAgentName": "Yardlet"]
        var marked = url
        try? marked.setResourceValues(values)
        #endif
    }

    static func save(_ data: Data, filename: String, mimeType: String, taskID: UUID) throws -> ToolJSON {
        guard data.count <= maximumBytes else {
            throw ConnectorToolArguments.Problem.invalid("The attachment exceeds the 25 MiB download limit.")
        }
        try Task.checkCancellation()
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appending(component: folderName(taskID: taskID), directoryHint: .isDirectory)
        #if os(Windows)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        #else
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        #endif
        do {
            #if os(Windows)
            let name = safeName(filename, longest: shortName)
            #else
            let name = safeName(filename)
            #endif
            let url = folder.appending(component: name, directoryHint: .notDirectory)
            try data.write(to: url, options: .withoutOverwriting)
            #if !os(Windows)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.nativePath)
            #endif
            mark(url)
            return .object(["path": .string(url.nativePath), "filename": .string(name), "size": .integer(Int64(data.count)),
                            "mimeType": .string(mimeType.isEmpty ? "application/octet-stream" : mimeType)])
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }
}
