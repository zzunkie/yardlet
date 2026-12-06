import Foundation

struct SimulatorBootRecordEntry: Codable, Equatable, Sendable {
    var device: SimulatorDeviceIdentity
    var boot: SimulatorBootIdentity
    var bootedAt: Date
}

struct SimulatorCopyRecordEntry: Codable, Equatable, Sendable {
    var device: SimulatorDeviceIdentity
    var source: SimulatorDeviceIdentity
    var madeAt: Date
}

protocol SimulatorBootRecordStore: Sendable {
    func load() -> [SimulatorBootRecordEntry]
    func save(_ entries: [SimulatorBootRecordEntry])
    func loadCopies() -> [SimulatorCopyRecordEntry]
    func saveCopies(_ copies: [SimulatorCopyRecordEntry])
}

struct SimulatorBootRecordFile: SimulatorBootRecordStore {
    let url: URL

    private struct Contents: Codable {
        var devices: [SimulatorBootRecordEntry]
        var copies: [SimulatorCopyRecordEntry]?
    }

    func load() -> [SimulatorBootRecordEntry] { contents().devices }

    func loadCopies() -> [SimulatorCopyRecordEntry] { contents().copies ?? [] }

    func save(_ entries: [SimulatorBootRecordEntry]) {
        var contents = contents()
        contents.devices = entries
        write(contents)
    }

    func saveCopies(_ copies: [SimulatorCopyRecordEntry]) {
        var contents = contents()
        contents.copies = copies.isEmpty ? nil : copies
        write(contents)
    }

    private func contents() -> Contents {
        guard let data = try? Data(contentsOf: url),
              let contents = try? JSONDecoder.simulatorRecord.decode(Contents.self, from: data)
        else { return Contents(devices: []) }
        return contents
    }

    private func write(_ contents: Contents) {
        guard !contents.devices.isEmpty || !(contents.copies ?? []).isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder.simulatorRecord.encode(contents) else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {}
    }
}

final class InMemorySimulatorBootRecord: SimulatorBootRecordStore, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [SimulatorBootRecordEntry]
    private var copies: [SimulatorCopyRecordEntry]

    init(_ entries: [SimulatorBootRecordEntry] = [], copies: [SimulatorCopyRecordEntry] = []) {
        self.entries = entries
        self.copies = copies
    }

    func load() -> [SimulatorBootRecordEntry] { lock.withLock { entries } }
    func save(_ entries: [SimulatorBootRecordEntry]) { lock.withLock { self.entries = entries } }
    func loadCopies() -> [SimulatorCopyRecordEntry] { lock.withLock { copies } }
    func saveCopies(_ copies: [SimulatorCopyRecordEntry]) { lock.withLock { self.copies = copies } }
}

private extension JSONEncoder {
    static var simulatorRecord: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var simulatorRecord: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
