import Crypto
import Foundation
import WinSDK

final class DotsResponseJournalFiles: DotsResponseJournal, @unchecked Sendable {
    static let live = DotsResponseJournalFiles(directory: PersonalAgentWindowsFolders.responses)

    private let directory: URL

    init(directory: URL) { self.directory = directory }

    func record(for key: DotsResponseKey) throws -> DotsResponseRecord? {
        try locked { try read(key) }
    }

    func claim(_ key: DotsResponseKey) throws -> Bool {
        try locked {
            guard try read(key) == nil else { return false }
            try store(.init(acknowledgement: nil), for: key)
            return true
        }
    }

    func release(_ key: DotsResponseKey) throws {
        try locked {
            guard try read(key) == .claimed else { throw DotsResponseJournalFailure.missingClaim }
            guard file(key).nativePath.withCString(encodedAs: UTF16.self, { DeleteFileW($0) }) else {
                throw DotsResponseJournalFailure.unreadable
            }
        }
    }

    func acknowledge(_ key: DotsResponseKey, _ acknowledgement: DotsResponseAcknowledgement) throws {
        try locked {
            guard let record = try read(key) else { throw DotsResponseJournalFailure.missingClaim }
            if case .claimed = record { try store(.init(acknowledgement: acknowledgement), for: key) }
        }
    }

    private func file(_ key: DotsResponseKey) -> URL {
        let name = SHA256.hash(data: Data(key.serialized.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: name + ".json")
    }

    private func read(_ key: DotsResponseKey) throws -> DotsResponseRecord? {
        guard let data = try StateFile.data(file(key)) else { return nil }
        guard let stored = try? JSONDecoder().decode(DotsResponseRecord.Stored.self, from: data),
              let record = DotsResponseRecord(stored) else { throw DotsResponseJournalFailure.unreadable }
        return record
    }

    private func store(_ stored: DotsResponseRecord.Stored, for key: DotsResponseKey) throws {
        let data = try JSONEncoder().encode(stored)
        let temporary = directory.appending(path: "." + Foundation.UUID().uuidString + ".tmp").nativePath
        guard let handle = Self.open(temporary, DWORD(CREATE_NEW)) else { throw DotsResponseJournalFailure.unreadable }
        var written: DWORD = 0
        let isWritten = data.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD(data.count), &written, nil) }
            && written == DWORD(data.count) && FlushFileBuffers(handle)
        CloseHandle(handle)
        let isMoved = isWritten && (try? StateFile.patiently { () throws -> Void in
            let moved = temporary.withCString(encodedAs: UTF16.self) { from in
                file(key).nativePath.withCString(encodedAs: UTF16.self) { to in
                    MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING) | DWORD(MOVEFILE_WRITE_THROUGH))
                }
            }
            guard moved else { throw DotsResponseJournalFailure.unreadable }
        }) != nil
        guard isMoved else {
            _ = temporary.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
            throw DotsResponseJournalFailure.unreadable
        }
    }

    private func locked<Value>(_ body: () throws -> Value) throws -> Value {
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) } catch {
            throw DotsResponseJournalFailure.unreadable
        }
        let path = directory.appending(path: ".lock").nativePath
        guard let handle = Self.open(path, DWORD(OPEN_ALWAYS), share: DWORD(FILE_SHARE_READ) | DWORD(FILE_SHARE_WRITE)) else {
            throw DotsResponseJournalFailure.unreadable
        }
        defer { CloseHandle(handle) }
        var place = OVERLAPPED()
        guard LockFileEx(handle, DWORD(LOCKFILE_EXCLUSIVE_LOCK), 0, 1, 0, &place) else {
            throw DotsResponseJournalFailure.unreadable
        }
        defer { UnlockFileEx(handle, 0, 1, 0, &place) }
        return try body()
    }

    private static func open(_ path: String, _ how: DWORD, share: DWORD = 0) -> HANDLE? {
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), share, nil, how, DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        return handle == INVALID_HANDLE_VALUE ? nil : handle
    }
}
