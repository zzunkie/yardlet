import Foundation
import Observation

enum StateFile {
    static func read<Value>(_ file: URL, _ decode: (Data) throws -> Value) throws -> Value? {
        StateFileWriter.shared.flush()
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            keepAside(file)
            throw error
        }
        do {
            return try decode(data)
        } catch {
            keepAside(file)
            throw error
        }
    }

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
        guard let contents else {
            if manager.fileExists(atPath: file.path(percentEncoded: false)) { try manager.removeItem(at: file) }
            return
        }
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: isPrivate ? [.posixPermissions: 0o700] : nil)
        if isPrivate {
            try writePrivately(contents, to: file)
        } else {
            try replace(file, with: contents)
        }
    }

    private static func replace(_ file: URL, with contents: Data) throws {
        #if os(Windows)
        for wait in retryWaits {
            do { return try contents.write(to: file, options: .atomic) } catch { Thread.sleep(forTimeInterval: wait) }
        }
        #endif
        try contents.write(to: file, options: .atomic)
    }

    #if os(Windows)
    private static let retryWaits: [TimeInterval] = [0.02, 0.05, 0.1, 0.2]
    #endif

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

    static func reportUnreadable(_ file: URL) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { StateFileFailures.shared.noteUnreadable(file) }
        }
    }

    private static func keepAside(_ file: URL) {
        let manager = FileManager.default
        let written = (try? manager.attributesOfItem(atPath: file.path(percentEncoded: false)))?[.modificationDate] as? Date
        let name = "\(file.deletingPathExtension().lastPathComponent)-unreadable-\(Int((written ?? Date()).timeIntervalSince1970))"
        let aside = file.deletingLastPathComponent().appending(path: name).appendingPathExtension(file.pathExtension)
        if !manager.fileExists(atPath: aside.path(percentEncoded: false)) {
            do { try manager.copyItem(at: file, to: aside) } catch { try? manager.moveItem(at: file, to: aside) }
        }
        reportUnreadable(file)
    }
}

@MainActor
@Observable
final class StateFileFailures {
    static let shared = StateFileFailures()

    private(set) var unreadable: [URL] = []
    private(set) var unsaved: [URL] = []
    @ObservationIgnored var isOn = NSClassFromString("XCTestCase") == nil

    func noteUnreadable(_ file: URL) {
        guard isOn, !unreadable.contains(file) else { return }
        unreadable.append(file)
    }

    func note(_ file: URL, saved: Bool) {
        guard isOn, unsaved.contains(file) == saved else { return }
        if saved { unsaved.removeAll { $0 == file } } else { unsaved.append(file) }
    }

    func reset() {
        unreadable = []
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
