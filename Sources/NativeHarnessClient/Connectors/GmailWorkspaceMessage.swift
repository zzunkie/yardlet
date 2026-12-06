import Foundation
import YardletAgentTools

struct GmailWorkspaceMessage {
    let remoteArguments: ToolJSON
    private let messageID: String
    private let download: (id: String, taskID: UUID)?

    init(arguments: ToolJSON, taskID: UUID?) throws {
        var fields = arguments.objectValue ?? [:]
        messageID = try GmailAPI.segment(ConnectorToolArguments.required(fields, "messageId"))
        if let requested = fields.removeValue(forKey: "attachmentId"), requested != .null {
            guard let id = requested.stringValue, let taskID else {
                throw ConnectorToolArguments.Problem.invalid("Downloading an attachment requires its ID and a calling task.")
            }
            download = (try GmailAPI.attachmentSegment(id), taskID)
            fields["messageFormat"] = .string("PLAIN_TEXT")
        } else {
            download = nil
        }
        remoteArguments = .object(fields)
    }

    static func exposedTool(_ tool: ToolJSON) -> ToolJSON {
        guard tool["name"] == .string("get_message"), var definition = tool.objectValue,
              var input = definition["inputSchema"]?.objectValue else { return tool }
        var properties = input["properties"]?.objectValue ?? [:]
        properties["attachmentId"] = ConnectorToolSchema.string("Save the listed attachment and return its local path (25 MiB max).")
        input["properties"] = .object(properties)
        definition["inputSchema"] = .object(input)
        if var message = definition["outputSchema"]?.objectValue {
            let string: ToolJSON = .object(["type": .string("string")])
            let integer: ToolJSON = .object(["type": .string("integer")])
            var definitions = message.removeValue(forKey: "$defs")?.objectValue
            if var attachment = definitions?["AttachmentMetadata"]?.objectValue,
               var properties = attachment["properties"]?.objectValue {
                properties["attachmentId"] = string
                properties["size"] = integer
                attachment["properties"] = .object(properties)
                definitions?["AttachmentMetadata"] = .object(attachment)
            }
            let file: ToolJSON = .object([
                "type": .string("object"), "required": .array([.string("path")]),
                "properties": .object(["path": string, "filename": string, "mimeType": string, "size": integer])
            ])
            var output: [String: ToolJSON] = ["type": .string("object"), "anyOf": .array([file, .object(message)])]
            output["$defs"] = definitions.map(ToolJSON.object)
            definition["outputSchema"] = .object(output)
        }
        return .object(definition)
    }

    func result(_ result: ToolJSON, api: GmailAPI) async throws -> ToolJSON {
        guard result["isError"] != .bool(true) else { return result }
        let blocks = result["content"]?.arrayValue ?? []
        let payload = result["structuredContent"] ?? blocks.first.flatMap(Self.textJSON)
        guard var message = payload?.objectValue, message["id"] == .string(messageID),
              let parts = message["attachments"]?.arrayValue, !parts.isEmpty else {
            if download != nil { throw Self.unknownAttachment }
            return result
        }
        let files: [GmailMessage.Attachment]
        do {
            files = try await api.attachmentMetadata(messageID: messageID)
        } catch {
            try Task.checkCancellation()
            if download != nil { throw error }
            return result
        }
        var byID: [String: MailAttachment] = [:]
        var byPosition: [String: MailAttachment] = [:]
        for part in files {
            byID[part.file.id] = part.file
            byPosition[part.partID] = part.file
        }
        func match(_ part: ToolJSON) -> (id: String, file: MailAttachment)? {
            if let position = part["partId"]?.stringValue, let file = byPosition[position] {
                return ("part:" + (position.isEmpty ? "root" : position), file)
            }
            guard let id = part["id"]?.stringValue, let file = byID[id] else { return nil }
            return (id, file)
        }
        if let download {
            guard let part = parts.first(where: { part in
                part["id"] == .string(download.id) || match(part)?.id == download.id
            }), let (_, file) = match(part) else { throw Self.unknownAttachment }
            let saved = try await api.downloadAttachment(messageID: messageID, attachment: file, taskID: download.taskID)
            return .object(["structuredContent": saved, "content": .array([Self.textBlock(saved)])])
        }

        message["attachments"] = .array(parts.map { part in
            guard let (id, file) = match(part), var fields = part.objectValue else { return part }
            fields["attachmentId"] = .string(id)
            fields["size"] = .integer(Int64(file.size))
            return .object(fields)
        })
        var updated = result.objectValue ?? [:]
        let enriched = ToolJSON.object(message)
        if result["structuredContent"] != nil { updated["structuredContent"] = enriched }
        updated["content"] = .array(blocks.map { block in
            Self.textJSON(block) == payload ? Self.textBlock(enriched) : block
        })
        return .object(updated)
    }

    private static let unknownAttachment = ConnectorToolArguments.Problem.invalid("This attachment was not listed for the requested Gmail message.")

    private static func textJSON(_ block: ToolJSON) -> ToolJSON? {
        guard block["type"] == .string("text"), let text = block["text"]?.stringValue else { return nil }
        return try? JSONDecoder().decode(ToolJSON.self, from: Data(text.utf8))
    }

    private static func textBlock(_ value: ToolJSON) -> ToolJSON {
        .object(["type": .string("text"), "text": .string(ConnectorToolArguments.text(value))])
    }
}
