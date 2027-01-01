import Foundation

struct MailFileRead {
    let accountID: UUID
    let cancel: @MainActor () -> Void
}

extension MailboxCenter {
    func readFile(of accountID: UUID, _ work: @escaping @Sendable () async throws -> Data) async throws -> Data {
        let id = UUID()
        let task = Task { try await work() }
        fileReads[id] = MailFileRead(accountID: accountID, cancel: { task.cancel() })
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        guard fileReads.removeValue(forKey: id) != nil, isEnabled, account(accountID) != nil else {
            throw CancellationError()
        }
        return try result.get()
    }

    func endFileReads(keeping accounts: Set<UUID>) {
        fileGeneration += 1
        for (id, read) in fileReads where !accounts.contains(read.accountID) {
            fileReads[id] = nil
            read.cancel()
        }
        fileReadsEnded?()
    }
}
