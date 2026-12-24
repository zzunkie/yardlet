import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class AppQuit {
    static let shutdownLimit: Swift.Duration = .seconds(5)
    private static let pause: Swift.Duration = .milliseconds(500)
    private static let tallest = 320.0
    private enum Stage { case running, asking, leaving, ended }

    private let model: AppModel
    private let owner: @MainActor () -> FrameworkElement?
    private let log = QAEventLog.shared
    private var stage = Stage.running
    private var ending: CheckedContinuation<Bool, Never>?
    var onLeave: @MainActor () -> Void = {}
    var onEnd: @MainActor () -> Void = {}
    var isLeaving: Bool { stage == .leaving || stage == .ended }

    init(model: AppModel, owner: @escaping @MainActor () -> FrameworkElement?) {
        self.model = model
        self.owner = owner
    }

    func mayClose() -> Bool {
        if stage != .ended { start() }
        return stage == .ended
    }

    func start() {
        switch stage {
        case .leaving, .ended: return
        case .asking: model.bringForwardFromMenuBar()
        case .running:
            guard question() != nil else { return leave() }
            stage = .asking
            model.bringForwardFromMenuBar()
            Task { [weak self] in await self?.ask() }
        }
    }

    private func question() -> QuitConfirmation? {
        let active = model.activeLocalSessions
        guard !active.isEmpty else { return nil }
        return QuitConfirmation(active: active, continuing: model.tasksContinuingAfterRestart(),
                                enabledSchedules: model.scheduledTasks.enabledCount)
    }

    private func ask() async {
        while let question = question(), let dialog = dialog(asking: question) {
            guard let operation = try? dialog.showAsync() else {
                try? await Task.sleep(for: Self.pause)
                continue
            }
            log.write("quit: asked")
            guard (try? await operation.get()) == .primary else {
                log.write("quit: kept open")
                stage = .running
                return
            }
            break
        }
        leave()
    }

    private func dialog(asking question: QuitConfirmation) -> ContentDialog? {
        guard let owner = owner(), let root = owner.xamlRoot else { return nil }
        let scroller = ScrollViewer()
        scroller.maxHeight = Self.tallest
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.verticalScrollBarVisibility = .auto
        scroller.content = ConversationStyle.text(question.message, size: ConversationStyle.calloutSize)
        let dialog = ContentDialog()
        dialog.title = question.title
        dialog.content = scroller
        dialog.primaryButtonText = question.quitButton
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.xamlRoot = root
        dialog.requestedTheme = owner.actualTheme
        return dialog
    }

    private func leave() {
        stage = .leaving
        log.write("quit: leaving")
        onLeave()
        Task {
            let finished = await withCheckedContinuation { continuation in
                ending = continuation
                Task {
                    await model.remoteControl?.shutdown()
                    await model.shutdown()
                    end(finished: true)
                }
                Task {
                    try? await Task.sleep(for: Self.shutdownLimit)
                    end(finished: false)
                }
            }
            log.write("quit: \(finished ? "finished" : "did not finish in time")")
            stage = .ended
            onEnd()
        }
    }

    private func end(finished: Bool) {
        ending?.resume(returning: finished)
        ending = nil
    }
}
