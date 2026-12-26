import Foundation
import Observation
import YardletRemote

enum StateFile {
    static func read<Value>(_ file: URL, _ decode: (Data) throws -> Value) throws -> Value? {
        StateFileWriter.shared.flush()
        let data: Data
        do {
            guard let saved = try KeptFile.read(file) else { return nil }
            data = saved
        } catch {
            reportUnreadable(file, isHeld: true)
            throw error
        }
        do {
            return try decode(data)
        } catch {
            setAside(file)
            throw error
        }
    }

    static func readOrSetAside<Value>(_ file: URL, _ decode: (Data) throws -> Value) throws -> Value? {
        guard let data = try data(file) else { return nil }
        do { return try decode(data) } catch {
            setAside(file)
            return nil
        }
    }

    static func readUnlessHeld<Value>(_ file: URL, _ decode: (Data) throws -> Value) throws -> Value? {
        StateFileWriter.shared.flush()
        do {
            let value = try readOrSetAside(file, decode)
            if value != nil { reportReadable(file) }
            return value
        } catch {
            reportUnreadable(file, isHeld: true)
            throw error
        }
    }

    static func waitUntilReadable(_ file: URL, first: Duration = .seconds(5), longest: Duration = .seconds(60)) async {
        var delay = first
        while await Task.detached(operation: { isHeld(file) }).value {
            do { try await Task.sleep(for: delay) } catch { return }
            delay = min(delay * 2, longest)
        }
        settle(file)
        await StateFileFailures.shared.noteReadable(file)
    }

    static func setAside(_ file: URL) {
        KeptFile.setAside(file)
        reportUnreadable(file)
    }

    static func data(_ file: URL) throws -> Data? { try KeptFile.read(file) }

    static func exists(_ file: URL) -> Bool { KeptFile.exists(file) }

    static func isHeld(_ file: URL) -> Bool { exists(file) && (try? Data(contentsOf: file)) == nil }

    static func remove(_ file: URL) throws { try KeptFile.remove(file) }

    static func settle(_ file: URL) { KeptFile.settle(file) }

    static func patiently<Value>(_ body: () throws -> Value) throws -> Value { try KeptFile.patiently(body) }

    static func save(_ file: URL, isPrivate: Bool = false, done: StateFileWriter.Done? = nil,
                     _ contents: @escaping @Sendable () throws -> Data?) {
        StateFileWriter.shared.write(file, done: { saved in
            StateFileFailures.shared.note(file, saved: saved)
            done?(saved)
        }) {
            try write(contents(), to: file, isPrivate: isPrivate)
        }
    }

    static func write(_ contents: Data?, to file: URL, isPrivate: Bool = false) throws {
        let manager = FileManager.default
        guard let contents else { return try KeptFile.remove(file) }
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: isPrivate ? [.posixPermissions: 0o700] : nil)
        try KeptFile.prepareToReplace(file)
        if isPrivate {
            try writePrivately(contents, to: file)
        } else {
            try replace(file, with: contents)
        }
    }

    private static func replace(_ file: URL, with contents: Data) throws {
        try KeptFile.patiently { try contents.write(to: file, options: .atomic) }
        #if os(Windows)
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        try? handle.synchronize()
        try? handle.close()
        #endif
    }

    private static func writePrivately(_ contents: Data, to file: URL) throws {
        #if os(Windows)
        try replace(file, with: contents)
        #else
        let temporary = file.deletingLastPathComponent()
            .appending(path: ".\(file.lastPathComponent).\(UUID().uuidString).tmp").path(percentEncoded: false)
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: contents)
            try handle.close()
            guard rename(temporary, file.path(percentEncoded: false)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            unlink(temporary)
            throw error
        }
        #endif
    }

    static func report(_ file: URL, saved: Bool) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { StateFileFailures.shared.note(file, saved: saved) }
        }
    }

    private static func reportReadable(_ file: URL) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { StateFileFailures.shared.noteReadable(file) }
        }
    }

    static func reportUnreadable(_ file: URL, isHeld: Bool = false) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { StateFileFailures.shared.noteUnreadable(file, isHeld: isHeld) }
        }
    }
}

@MainActor
@Observable
final class StateFileFailures {
    static let shared = StateFileFailures()

    private(set) var unreadable: [URL] = []
    private(set) var unsaved: [URL] = []
    @ObservationIgnored var isOn = NSClassFromString("XCTestCase") == nil
    @ObservationIgnored private var held: Set<URL> = []

    func noteUnreadable(_ file: URL, isHeld: Bool = false) {
        guard isOn else { return }
        if !isHeld { held.remove(file) }
        guard !unreadable.contains(file) else { return }
        unreadable.append(file)
        if isHeld { held.insert(file) }
    }

    func noteReadable(_ file: URL) {
        guard held.remove(file) != nil else { return }
        unreadable.removeAll { $0 == file }
    }

    func note(_ file: URL, saved: Bool) {
        guard isOn, unsaved.contains(file) == saved else { return }
        if saved { unsaved.removeAll { $0 == file } } else { unsaved.append(file) }
    }

    func reset() {
        unreadable = []
        held = []
        unsaved = []
    }

    var notice: String? {
        var sentences: [String] = []
        if !unreadable.isEmpty {
            sentences.append(L10n.format("Yardlet couldn't read %@, so what it holds isn't shown. A copy is kept in the same folder.",
                                         Self.names(unreadable)))
        }
        if !unsaved.isEmpty {
            sentences.append(L10n.format("Yardlet couldn't save %@. Changes made since then are lost when Yardlet quits.",
                                         Self.names(unsaved)))
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    private static func names(_ files: [URL]) -> String {
        files.map { ProjectSidebarPresentation.abbreviatedPath(for: $0) }.joined(separator: ", ")
    }
}
