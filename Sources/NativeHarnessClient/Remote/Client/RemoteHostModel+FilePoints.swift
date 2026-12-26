import Foundation
import YardletRemote

extension RemoteHostModel {
    func filePoints(in taskID: String) async throws -> [ClaudeConversationPoint] {
        try await fileRewind(taskID, action: .points).points.map { points in
            points.map { Self.filePoint($0.id, text: $0.text) }
        } ?? []
    }

    func previewFiles(_ pointID: String, in taskID: String, session: SessionRecord) async throws -> FileRewindPreview {
        let value = try await fileRewind(taskID, action: .preview, pointID: pointID)
        guard let receipt = value.receipt.flatMap(UUID.init(uuidString:)) else { throw refusal(nil) }
        return FileRewindPreview(id: receipt, session: session, point: Self.filePoint(pointID, text: ""),
                                 result: Self.fileRewindResult(value), fileFingerprints: [:])
    }

    func restoreFiles(_ preview: FileRewindPreview, in taskID: String) async throws -> HarnessFileRewindResult {
        Self.fileRewindResult(try await fileRewind(taskID, action: .restore, receipt: preview.id.uuidString, confirmed: true))
    }

    private func fileRewind(_ taskID: String, action: RemoteFileRewindAction, pointID: String? = nil,
                            receipt: String? = nil, confirmed: Bool = false) async throws -> RemoteFileRewind {
        let response = await response(to: .fileRewind(taskID: taskID, action: action, pointID: pointID,
                                                     receipt: receipt, confirmed: confirmed))
        guard response.ok, let value = response.rewind else { throw refusal(response.error) }
        return value
    }

    private func refusal(_ error: RemoteError?) -> RemoteWorkspaceFiles.Refusal {
        .init(Self.message(for: error ?? RemoteError(.unavailable), host: name))
    }

    private static func filePoint(_ id: String, text: String) -> ClaudeConversationPoint {
        ClaudeConversationPoint(id: id, text: text, previousAssistantID: nil, hasAttachments: false, precedingEntries: [])
    }

    private static func fileRewindResult(_ value: RemoteFileRewind) -> HarnessFileRewindResult {
        HarnessFileRewindResult(
            canRewind: value.canRewind == true,
            error: value.canRewind == false ? L10n.string("File restore is unavailable.") : nil, filesChanged: value.files,
            insertions: value.insertions, deletions: value.deletions, skippedLinks: value.skippedLinks, inFlight: value.inFlight)
    }
}
