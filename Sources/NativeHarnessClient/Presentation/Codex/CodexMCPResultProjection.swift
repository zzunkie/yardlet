import Foundation

struct CodexMCPResultProjection: Equatable, Sendable {
    enum Block: Equatable, Sendable, Identifiable {
        case text(id: String, text: String)
        case image(id: String, data: Data, mimeType: String)
        case resourceLink(id: String, link: ResourceLink)

        var id: String {
            switch self {
            case let .text(id, _), let .image(id, _, _), let .resourceLink(id, _): id
            }
        }
    }

    struct ResourceLink: Equatable, Sendable {
        let name: String
        let title: String?
        let uri: String
        let description: String?
        let mimeType: String?
        var remoteURL: URL? = nil

        var label: String {
            [title, name, uri].lazy.compactMap { $0 }.first { !$0.isEmpty } ?? uri
        }

        var openableURL: URL? {
            if let remoteURL { return remoteURL }
            guard let url = URL(string: uri), let scheme = url.scheme?.lowercased() else { return nil }
            switch scheme {
            case "http", "https":
                guard let host = url.host(), !host.isEmpty else { return nil }
                return url
            case "file":
                guard ["", "localhost"].contains(url.host()?.lowercased() ?? "") else { return nil }
                let path = url.path(percentEncoded: false)
                guard PathRules.current.isAbsolute(path) else { return nil }
                guard var local = URLComponents(url: URL(filePath: path), resolvingAgainstBaseURL: false)
                else { return nil }
                local.percentEncodedFragment = url.fragment(percentEncoded: true)
                return local.url
            default:
                return nil
            }
        }
    }

    let blocks: [Block]

    var isEmpty: Bool { blocks.isEmpty }

    var textBlockCount: Int {
        blocks.filter { if case .text = $0 { return true } else { return false } }.count
    }

    var imageBlockCount: Int {
        blocks.filter { if case .image = $0 { return true } else { return false } }.count
    }

    init(blocks: [Block]) { self.blocks = blocks }

    init(result: JSONValue?, itemID: String = "mcp") {
        let content: [JSONValue]
        switch result {
        case let .some(.array(values)):
            content = values
        case let .some(value):
            content = value["content"]?.arrayValue ?? []
        case .none:
            content = []
        }
        var blocks: [Block] = []
        for (offset, entry) in content.enumerated() {
            let id = "\(itemID)#\(offset)"
            switch entry["type"]?.stringValue {
            case "text":
                if let text = entry["text"]?.stringValue, !text.isEmpty {
                    blocks.append(.text(id: id, text: text))
                }
            case "image":
                if let image = Self.image(
                    id: id,
                    payload: entry["data"]?.stringValue,
                    declaredMIMEType: entry["mimeType"]?.stringValue
                ) {
                    blocks.append(image)
                }
            case "resource":
                let resource = entry["resource"]
                if let text = resource?["text"]?.stringValue, !text.isEmpty {
                    blocks.append(.text(id: id, text: text))
                } else if let image = Self.image(
                    id: id,
                    payload: resource?["blob"]?.stringValue,
                    declaredMIMEType: resource?["mimeType"]?.stringValue,
                    requiresImageMIMEType: true
                ) {
                    blocks.append(image)
                }
            case "resource_link":
                if let link = Self.resourceLink(entry) {
                    blocks.append(.resourceLink(id: id, link: link))
                }
            default:
                continue
            }
        }
        self.blocks = blocks
    }

    private static func resourceLink(_ entry: JSONValue) -> ResourceLink? {
        func field(_ key: String) -> String? {
            guard let value = entry[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty
            else { return nil }
            return value
        }
        let name = field("name")
        let uri = field("uri")
        guard name != nil || uri != nil else { return nil }
        return ResourceLink(
            name: name ?? "",
            title: field("title"),
            uri: uri ?? "",
            description: field("description"),
            mimeType: field("mimeType")
        )
    }

    private static func image(
        id: String,
        payload: String?,
        declaredMIMEType: String?,
        requiresImageMIMEType: Bool = false
    ) -> Block? {
        guard let payload, !payload.isEmpty else { return nil }
        var mimeType = declaredMIMEType
        var encoded = payload
        if payload.hasPrefix("data:"), let comma = payload.firstIndex(of: ",") {
            let header = payload[payload.index(payload.startIndex, offsetBy: 5)..<comma]
            guard header.hasSuffix(";base64") else { return nil }
            let declared = header.dropLast(";base64".count)
            if !declared.isEmpty { mimeType = String(declared) }
            encoded = String(payload[payload.index(after: comma)...])
        }
        let mediaType = mimeType ?? "image/png"
        if requiresImageMIMEType, !mediaType.hasPrefix("image/") { return nil }
        guard let data = Data(base64Encoded: encoded, options: [.ignoreUnknownCharacters]),
              !data.isEmpty
        else { return nil }
        return .image(id: id, data: data, mimeType: mediaType)
    }
}

extension CodexMCPToolItem {
    var errorMessage: String? {
        guard let error else { return nil }
        let message = error["message"]?.stringValue ?? error.stringValue
        guard let message, !message.isEmpty else { return nil }
        return message
    }

    var wasRefusedForApproval: Bool {
        errorMessage == "MCP tool call requires approval, but approval policy is never"
    }
}
