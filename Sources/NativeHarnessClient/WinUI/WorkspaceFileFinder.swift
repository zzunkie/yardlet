import Foundation

@MainActor
final class WorkspaceFileFinder {
    struct Question: Equatable {
        let paths: [String]
        let isLimited: Bool
        let query: String
    }

    nonisolated static let looksAtOnce = 1_500

    var onAnswer: (Question, [String]) -> Void = { _, _ in }
    private(set) var answered: Question?
    private let pause: Duration
    private(set) var asked: Question?
    private var found: [String] = []
    private var isPausing = false
    private var search: Task<Void, Never>?
    private var press: (@MainActor (String) -> Void)?

    init(pause: Duration = .milliseconds(120)) {
        self.pause = pause
    }

    func ask(_ question: Question, afterPause: Bool = false) {
        guard question != asked else { return }
        if question.query != asked?.query { press = nil }
        asked = question
        guard question != answered else {
            search?.cancel()
            isPausing = false
            return
        }
        if Self.isQuick(question) {
            search?.cancel()
            answer(question, WorkspaceFilesState.matches(question.query, in: question.paths))
        } else {
            find(question, afterPause: afterPause)
        }
    }

    func open(_ question: Question, with open: @escaping @MainActor (String) -> Void) {
        ask(question)
        guard question != answered else {
            if let path = found.first { open(path) }
            return
        }
        press = open
        if isPausing { find(question, afterPause: false) }
    }

    func forgetPress() { press = nil }

    func stop() {
        search?.cancel()
        press = nil
        asked = nil
        isPausing = false
    }

    nonisolated static func isQuick(_ question: Question) -> Bool {
        question.paths.count * question.query.split(whereSeparator: \.isWhitespace).count <= looksAtOnce
    }

    private func find(_ question: Question, afterPause: Bool) {
        search?.cancel()
        isPausing = afterPause
        search = Task { [weak self, pause] in
            if afterPause {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled else { return }
                self?.isPausing = false
            }
            let work = Task.detached(priority: .userInitiated) {
                WorkspaceFilesState.matches(question.query, in: question.paths) { Task.isCancelled }
            }
            let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, self.asked == question else { return }
            self.answer(question, found)
        }
    }

    private func answer(_ question: Question, _ paths: [String]) {
        isPausing = false
        answered = question
        found = paths
        onAnswer(question, paths)
        guard let press else { return }
        self.press = nil
        if let path = paths.first { press(path) }
    }
}
