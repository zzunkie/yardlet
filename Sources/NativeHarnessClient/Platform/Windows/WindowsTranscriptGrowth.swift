import Foundation

enum WindowsTranscriptGrowth {
    static let rest: TimeInterval = 5 * 60
    private static let patience: DispatchTimeInterval = .seconds(2)

    static func isPossible(isSeen: Bool, isWorking: Bool, lastWork: Date?, now: Date) -> Bool {
        isSeen || isWorking || lastWork.map { now.timeIntervalSince($0) < rest } == true
    }

    static func need(_ ask: @escaping @MainActor () -> Bool) -> WindowsFolderWatcher.Need {
        {
            let answer = Answer(), isDone = DispatchSemaphore(value: 0)
            Task { @MainActor in
                answer.isNeeded = ask()
                isDone.signal()
            }
            return isDone.wait(timeout: .now() + patience) == .timedOut || answer.isNeeded
        }
    }

    private final class Answer: @unchecked Sendable {
        var isNeeded = true
    }
}
