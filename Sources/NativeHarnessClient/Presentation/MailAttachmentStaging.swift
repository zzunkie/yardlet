import Foundation

enum MailAttachmentStaging {
    static let maxFiles = 20
    static let maxBytes = GmailAttachmentFiles.limit
    static let folderPrefix = "yardlet-mail-compose-"
    static let launchID = UUID().uuidString.lowercased()

    static func folder(in root: URL = FileManager.default.temporaryDirectory,
                       launchID: String = Self.launchID) -> URL {
        root.appending(path: folderPrefix + launchID, directoryHint: .isDirectory)
    }

    static func isStaged(_ url: URL, in root: URL = FileManager.default.temporaryDirectory,
                         launchID: String = Self.launchID) -> Bool {
        let base = folder(in: root, launchID: launchID).resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        let prefix = base.hasSuffix("/") ? base : base + "/"
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        return path.hasPrefix(prefix)
    }

    static func currentBytes(of composition: MailComposition) -> Int {
        let files = composition.attachments + composition.inlineImages.map(\.fileURL)
        return files.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return sum + size
        }
    }

    static func validateAndAdd(_ urls: [URL], to composition: inout MailComposition) -> String? {
        var added: [URL] = []
        var totalBytes = currentBytes(of: composition)
        let existingCount = composition.attachments.count + composition.inlineImages.count
        for raw in urls {
            let url = raw.standardizedFileURL
            guard url.isFileURL else { continue }
            if composition.attachments.contains(url) || added.contains(url) { continue }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isDirectory != true, let size = values.fileSize else {
                return L10n.format("“%@” is not a readable file.", url.lastPathComponent)
            }
            if existingCount + added.count >= maxFiles {
                return L10n.format("You can attach at most %lld files to one message.", maxFiles)
            }
            if totalBytes + size > maxBytes {
                return GmailOutgoingMessage.Problem.attachmentsTooLarge(bytes: totalBytes + size).localizedDescription
            }
            totalBytes += size
            added.append(url)
        }
        composition.attachments.append(contentsOf: added)
        return nil
    }

    static func stageImage(_ data: Data, preferredName: String = "Pasted image",
                           fileExtension: String = "png", existing: [URL] = [],
                           currentBytes: Int = 0,
                           in root: URL = FileManager.default.temporaryDirectory,
                           launchID: String = Self.launchID) throws -> URL {
        guard !data.isEmpty else {
            throw MailFailure(kind: .unavailable, message: L10n.string("The pasted image is empty."))
        }
        if currentBytes + data.count > maxBytes {
            throw GmailOutgoingMessage.Problem.attachmentsTooLarge(bytes: currentBytes + data.count)
        }
        let directory = folder(in: root, launchID: launchID)
        let manager = FileManager.default
        if let attrs = try? manager.attributesOfItem(atPath: directory.path(percentEncoded: false)),
           (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
            throw MailFailure(kind: .unavailable, message: L10n.string("The temporary attachment folder could not be opened."))
        }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        let ext = fileExtension.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).lowercased()
        let safeExt = ext.isEmpty ? "png" : ext
        let stem = MailRichText.sanitizedFilename(preferredName)
        let taken = Set(existing.map { $0.lastPathComponent.lowercased() })
        var chosenName = "\(stem).\(safeExt)"
        var counter = 2
        while taken.contains(chosenName.lowercased())
            || manager.fileExists(atPath: directory.appending(path: chosenName).path(percentEncoded: false)) {
            chosenName = "\(stem) \(counter).\(safeExt)"
            counter += 1
        }
        let target = directory.appending(path: chosenName)
        try data.write(to: target, options: .atomic)
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path(percentEncoded: false))
        return target
    }

    static func removeIfStaged(_ url: URL, in root: URL = FileManager.default.temporaryDirectory,
                               launchID: String = Self.launchID) {
        guard isStaged(url, in: root, launchID: launchID) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func removeStaged(of composition: MailComposition,
                             in root: URL = FileManager.default.temporaryDirectory,
                             launchID: String = Self.launchID) {
        for url in composition.attachments { removeIfStaged(url, in: root, launchID: launchID) }
        for image in composition.inlineImages { removeIfStaged(image.fileURL, in: root, launchID: launchID) }
    }

    static func removeLeft(olderThan age: TimeInterval = 12 * 3_600,
                           in root: URL = FileManager.default.temporaryDirectory,
                           now: Date = .now) {
        let manager = FileManager.default
        let current = folderPrefix + launchID
        guard let entries = try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for url in entries where url.lastPathComponent.hasPrefix(folderPrefix) && url.lastPathComponent != current {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                try? manager.removeItem(at: url)
                continue
            }
            if let modified = values?.contentModificationDate, now.timeIntervalSince(modified) >= age {
                try? manager.removeItem(at: url)
            }
        }
    }
}
