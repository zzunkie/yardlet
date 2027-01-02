import Foundation

extension MailWindowState {
    func attachFiles(_ urls: [URL]) {
        guard var current = composition, !isLeaving else { return }
        if let problem = MailAttachmentStaging.validateAndAdd(urls, to: &current) {
            writingFailure = problem
        } else {
            writingFailure = nil
        }
        composition = current
    }

    func attachPastedImage(_ data: Data) {
        guard var current = composition, !isLeaving else { return }
        guard current.attachments.count + current.inlineImages.count < MailAttachmentStaging.maxFiles else {
            writingFailure = L10n.format("You can attach at most %lld files to one message.", MailAttachmentStaging.maxFiles)
            return
        }
        do {
            let url = try MailAttachmentStaging.stageImage(
                data,
                existing: current.attachments + current.inlineImages.map(\.fileURL),
                currentBytes: MailAttachmentStaging.currentBytes(of: current)
            )
            current.attachments.append(url)
            writingFailure = nil
            composition = current
        } catch {
            writingFailure = error.localizedDescription
        }
    }

    func removeAttachment(_ url: URL) {
        guard var current = composition, !isLeaving else { return }
        current.attachments.removeAll { $0 == url }
        composition = current
        MailAttachmentStaging.removeIfStaged(url)
    }

    func makeInlineImage(from url: URL) -> MailInlineImage? {
        guard let current = composition, !isLeaving else { return nil }
        let clean = url.standardizedFileURL
        guard let values = try? clean.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]),
              values.isRegularFile == true, values.isDirectory != true, let size = values.fileSize else {
            writingFailure = L10n.format("“%@” is not a readable file.", clean.lastPathComponent)
            return nil
        }
        let total = MailAttachmentStaging.currentBytes(of: current) + size
        if total > MailAttachmentStaging.maxBytes {
            writingFailure = GmailOutgoingMessage.Problem.attachmentsTooLarge(bytes: total).localizedDescription
            return nil
        }
        let mimeType = FileTypes.mimeType(forExtension: clean.pathExtension) ?? "image/png"
        writingFailure = nil
        return MailInlineImage(
            contentID: "img-\(UUID().uuidString.lowercased())@yardlet.invalid",
            filename: clean.lastPathComponent,
            mimeType: mimeType,
            fileURL: clean
        )
    }

    func updateRichBody(plain: String, html: String?, inlineImages: [MailInlineImage]) {
        guard var current = composition, !isLeaving else { return }
        let removedInline = current.inlineImages.filter { existing in
            !inlineImages.contains { $0.fileURL == existing.fileURL }
        }
        current.body = plain
        current.htmlBody = html
        current.inlineImages = inlineImages
        composition = current
        for image in removedInline {
            MailAttachmentStaging.removeIfStaged(image.fileURL)
        }
    }
}
