import Foundation
import YardletAgentTools
import YardletRemote

enum MailAttachmentDownload {
    static let maximumBytes = 25 * 1024 * 1024

    static func safeName(_ filename: String) -> String {
        let leaf = filename.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? ""
        let cleaned = leaf.components(separatedBy: CharacterSet(charactersIn: ":*?\"<>|")).joined(separator: "_")
        var name = RemoteFileDownload.safeName(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if name.isEmpty { name = "attachment" }
        if PathRules.isReadAsAnotherNameOnWindows(name) { name = "attachment-" + name }
        return name
    }

    static func save(_ data: Data, filename: String, mimeType: String, taskID: UUID) throws -> ToolJSON {
        guard data.count <= maximumBytes else {
            throw ConnectorToolArguments.Problem.invalid("The attachment exceeds the 25 MiB download limit.")
        }
        try Task.checkCancellation()
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appending(component: "yardlet-mail-\(taskID.uuidString)-\(UUID().uuidString)",
                                                          directoryHint: .isDirectory)
        #if os(Windows)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        #else
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        #endif
        do {
            let name = safeName(filename)
            let url = folder.appending(component: name, directoryHint: .notDirectory)
            try data.write(to: url, options: .withoutOverwriting)
            #if os(Windows)
            DownloadMark.set(on: url)
            #else
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.nativePath)
            #endif
            return .object(["path": .string(url.nativePath), "filename": .string(name), "size": .integer(Int64(data.count)),
                            "mimeType": .string(mimeType.isEmpty ? "application/octet-stream" : mimeType)])
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }
}
