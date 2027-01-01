import Foundation
import YardletRemote

final class PersonalAgentPreviewFile: Identifiable {
    let id = UUID()
    let url: URL
    private let directory: URL

    init(download: PersonalAgentDownload) throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "yardlet-dot-" + UUID().uuidString)
        #if os(Windows)
        url = directory.appending(path: MailAttachmentDownload.safeName(download.name, longest: MailAttachmentDownload.shortName))
        #else
        let name = RemoteFileDownload.visible(URL(filePath: download.name).lastPathComponent)
        url = directory.appending(path: name.isEmpty || name == "." || name == ".." ? "attachment" : name)
        #endif
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        do {
            try StateFile.write(download.data, to: url, isPrivate: true)
#if os(Windows)
            DownloadMark.set(on: url)
#endif
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
