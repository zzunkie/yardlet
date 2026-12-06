import Foundation

final class StateFileWriter: @unchecked Sendable {
    typealias Write = @Sendable () throws -> Void
    typealias Done = @MainActor @Sendable (Bool) -> Void

    static let shared = StateFileWriter()

    private enum Target: Hashable {
        case file(URL)
        case preference(ObjectIdentifier, String)
    }

    private struct Waiting {
        var write: Write
        var done: [Done]
    }

    private let queue = DispatchQueue(label: "Yardlet.stateFiles", qos: .utility)
    private let lock = NSLock()
    private var waiting: [Target: Waiting] = [:]

    func write(_ file: URL, done: Done? = nil, _ write: @escaping Write) {
        hand(write, to: .file(file.standardizedFileURL), done: done)
    }

    func write(_ key: String, in defaults: UserDefaults, _ write: @escaping Write) {
        hand(write, to: .preference(ObjectIdentifier(defaults), key), done: nil)
    }

    private func hand(_ write: @escaping Write, to key: Target, done: Done?) {
        let queued = lock.withLock {
            let queued = waiting[key] != nil
            waiting[key] = Waiting(write: write, done: (waiting[key]?.done ?? []) + (done.map { [$0] } ?? []))
            return queued
        }
        guard !queued else { return }
        queue.async { [self] in
            guard let next = lock.withLock({ waiting.removeValue(forKey: key) }) else { return }
            let saved = (try? next.write()) != nil
            guard !next.done.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { for done in next.done { done(saved) } }
            }
        }
    }

    func flush() {
        queue.sync {}
    }

    func flushed() async {
        let queue = queue
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { done.resume() }
        }
    }
}
