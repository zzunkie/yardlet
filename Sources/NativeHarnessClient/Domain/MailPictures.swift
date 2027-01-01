import Foundation

enum MailPictures {
    static let pictureLimit = 2 * 1024 * 1024
    static let messageLimit = 5 * 1024 * 1024
    static let threadLimit = 15 * 1024 * 1024
    static let countLimit = 40
    static let parallelReads = 5

    struct File<Content: Sendable>: Sendable {
        let message: Int
        let size: Int
        let content: Content
    }

    static func names(in html: String?) -> Set<String> {
        guard let html, html.range(of: "cid:", options: .caseInsensitive) != nil else { return [] }
        let source = html as NSString
        return Set(places(in: html).map { name(source.substring(with: $0.range(at: 2))) })
    }

    static func name(_ contentID: String) -> String {
        let bare = contentID.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\r\n"))
        return bare.removingPercentEncoding ?? bare
    }

    static func isShown(_ data: Data) -> Bool { data.count <= pictureLimit && ImageFileKind(head: data)?.sentType != nil }

    static func placed(_ pictures: [String: Data], in html: String?) -> String? {
        placing(pictures, in: html).html
    }

    static func placing(_ pictures: [String: Data], in html: String?) -> (html: String?, names: Set<String>) {
        guard let html, !pictures.isEmpty else { return (html, []) }
        let source = html as NSString
        var output = "", last = 0, left = messageLimit
        var names: Set<String> = []
        for place in places(in: html) {
            let found = name(source.substring(with: place.range(at: 2)))
            guard let data = pictures[found], data.count <= left, isShown(data),
                  let type = ImageFileKind(head: data)?.sentType else { continue }
            left -= data.count
            names.insert(found)
            output += source.substring(with: NSRange(location: last, length: place.range.location - last))
            output += source.substring(with: place.range(at: 1)) + "data:\(type);base64," + data.base64EncodedString()
            last = place.range.location + place.range.length
        }
        return (output + source.substring(from: last), names)
    }

    static func load<Content: Sendable, Picture: Sendable>(
        _ files: [File<Content>], read: @escaping @Sendable (File<Content>) async throws -> Picture
    ) async throws -> [Picture] {
        var left = threadLimit
        var used: [Int: Int] = [:]
        let chosen = files.sorted { $0.message > $1.message }.filter { file in
            guard (1...pictureLimit).contains(file.size), file.size <= left,
                  used[file.message, default: 0] + file.size <= messageLimit else { return false }
            left -= file.size
            used[file.message, default: 0] += file.size
            return true
        }.prefix(countLimit)
        var found: [Picture] = []
        for start in stride(from: 0, to: chosen.count, by: parallelReads) {
            let batch = chosen.dropFirst(start).prefix(parallelReads)
            await withTaskGroup(of: Picture?.self) { group in
                for file in batch { group.addTask { try? await read(file) } }
                for await picture in group { if let picture { found.append(picture) } }
            }
            try Task.checkCancellation()
        }
        return found
    }

    static func fitting(_ thread: MailThread, bytes limit: Int) -> MailThread {
        var size = thread.messages.reduce(0) { $0 + ($1.html?.utf8.count ?? 0) }
        guard size > limit else { return thread }
        var thread = thread
        for index in thread.messages.indices where size > limit {
            guard let html = thread.messages[index].html else { continue }
            let bare = NSMutableString(string: html)
            let pictures = data?.matches(in: html, range: NSRange(location: 0, length: bare.length)) ?? []
            for picture in pictures.reversed() where size > limit {
                bare.replaceCharacters(in: picture.range, with: "cid:")
                size -= picture.range.length - 4
            }
            thread.messages[index].html = String(bare)
        }
        return thread
    }

    private static let data = try? NSRegularExpression(pattern: "data:image/(png|jpeg|gif|webp);base64,[A-Za-z0-9+/=]*")

    private static func places(in html: String) -> [NSTextCheckingResult] {
        pattern?.matches(in: html, range: NSRange(location: 0, length: (html as NSString).length)) ?? []
    }

    private static let pattern = try? NSRegularExpression(
        pattern: #"((?:\b(?:src|background)\s*=\s*|url\(\s*)["']?\s*)cid:([^"'\s)>]+)"#, options: .caseInsensitive)
}

extension MIMEPart {
    var pictures: [String: Data] {
        var found: [String: Data] = [:]
        func walk(_ part: MIMEPart) {
            if let id = part.header("Content-ID"), part.contentType.hasPrefix("image/"), found[MailPictures.name(id)] == nil {
                found[MailPictures.name(id)] = part.body
            }
            part.children.forEach(walk)
        }
        walk(self)
        return found
    }
}
