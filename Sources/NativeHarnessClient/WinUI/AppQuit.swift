import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class AppQuit {
    static let shutdownLimit: Swift.Duration = .seconds(5)
    private static let pause: Swift.Duration = .milliseconds(500)
    private static let readLimit: Swift.Duration = .seconds(1)
    private static let tallest = 320.0
    private enum Stage { case running, asking, leaving, ended }

    private let model: AppModel
    private let updater: WindowsUpdater?
    private let owner: @MainActor () -> FrameworkElement?
    private let log = QAEventLog.shared
    private var stage = Stage.running
    private var ending: CheckedContinuation<Bool, Never>?
    private var asked: FrameworkElement?
    private var codexTerminals: [QuitBackgroundWork] = []
    private var reading: CheckedContinuation<[QuitBackgroundWork], Never>?
    var bringForward: @MainActor (FrameworkElement?) -> Void = { _ in }
    var onLeave: @MainActor () -> Void = {}
    var onEnd: @MainActor () -> Void = {}
    var isSigningIn: @MainActor () -> Bool = { false }
    var unsavedNotes: @MainActor () -> [String] = { [] }
    private(set) var reopens = false
    var isAsking: Bool { stage == .asking }
    var isLeaving: Bool { stage == .leaving || stage == .ended }

    init(model: AppModel, updater: WindowsUpdater?, owner: @escaping @MainActor () -> FrameworkElement?) {
        self.model = model
        self.updater = updater
        self.owner = owner
    }

    func mayClose() -> Bool {
        if stage != .ended { start() }
        return stage == .ended
    }

    func start() {
        ask({ await $0.askToQuit() }, else: { $0.leave() })
    }

    func restart() {
        guard stage == .running else { return start() }
        reopens = true
        start()
    }

    func offerUpdate() {
        guard updater?.line != nil, updater?.isWaiting == false else { return }
        ask({ await $0.askToUpdate() }, else: { $0.leave(.whileWatched) })
    }

    private func ask(_ question: @escaping @MainActor (AppQuit) async -> Void,
                     else leave: @escaping @MainActor (AppQuit) -> Void) {
        switch stage {
        case .leaving, .ended: return
        case .asking: bringForward(asked)
        case .running:
            codexTerminals = []
            guard !endsNothing || model.mayHaveCodexTerminals else { return leave(self) }
            stage = .asking
            Task {
                if model.mayHaveCodexTerminals { codexTerminals = await readCodexTerminals() }
                guard !endsNothing else { return settle { leave(self) } }
                WindowsDialogThread.cancelAll()
                model.bringForwardFromMenuBar()
                await question(self)
            }
        }
    }

    private var background: [QuitBackgroundWork] {
        QuitBackgroundWork.merged(model.backgroundWorkQuitEnds, reading: codexTerminals)
    }

    private var endsNoWork: Bool { model.activeLocalSessions.isEmpty && background.isEmpty }
    private var endsNothing: Bool { endsNoWork && unsavedNotes().isEmpty }

    private func readCodexTerminals() async -> [QuitBackgroundWork] {
        await withCheckedContinuation { continuation in
            reading = continuation
            Task { finishReading(await model.codexTerminalsQuitEnds()) }
            Task {
                try? await Task.sleep(for: Self.readLimit)
                finishReading([])
            }
        }
    }

    private func finishReading(_ found: [QuitBackgroundWork]) {
        reading?.resume(returning: found)
        reading = nil
    }

    private func askToQuit() async {
        let answer = await answer(naming: "quit", quitDialog)
        guard answer == nil || answer == .primary else { return keepOpen() }
        settle { self.leave() }
    }

    private func quitDialog(_ active: [SessionRecord]) -> ContentDialog {
        let notes = unsavedNotes()
        let question = endsNoWork && !notes.isEmpty ? nil
            : QuitConfirmation(active: active, continuing: model.tasksContinuingAfterRestart(),
                               background: background, enabledSchedules: model.scheduledTasks.enabledCount)
        let words = NotesLeaving.quitting(question, notes: notes)
        let dialog = Self.dialog(words.title, words.message)
        dialog.primaryButtonText = words.button
        dialog.defaultButton = .close
        return dialog
    }

    private func askToUpdate() async {
        guard !model.activeLocalSessions.isEmpty else {
            let answer = await answer(naming: "update", quitDialog)
            guard answer == nil || answer == .primary else { return keepOpen() }
            return settle { self.leave(.whileWatched) }
        }
        let answer = await answer(naming: "update", updateDialog)
        guard let answer else { return settle { self.leave(.whileWatched) } }
        switch answer {
        case .primary: settle { self.waitForTasks() }
        case .secondary: settle { self.leave(.whileWatched) }
        default: keepOpen()
        }
    }

    private func updateDialog(_ active: [SessionRecord]) -> ContentDialog {
        let explanation = YardletUpdateOffer.explanation(active: active, continuing: model.tasksContinuingAfterRestart(),
                                                          background: background)
        let dialog = Self.dialog(YardletUpdateOffer.question(version: updater?.downloaded),
                                 NotesLeaving.added(to: explanation, notes: unsavedNotes()))
        dialog.primaryButtonText = YardletUpdateOffer.waitForTasks.title
        dialog.secondaryButtonText = YardletUpdateOffer.installNow.title
        dialog.defaultButton = .primary
        return dialog
    }

    private func settle(_ next: @MainActor () -> Void) {
        guard stage == .asking else { return }
        stage = .running
        next()
    }

    private func keepOpen() {
        reopens = false
        settle { log.write("quit: kept open") }
    }

    private func waitForTasks() {
        updater?.waitForTasks(activeTasks: { [weak model, isSigningIn, unsavedNotes] in
            (model?.activeLocalSessions.count ?? 0)
                + (DialogLeaving.holdsTyping || isSigningIn() || !unsavedNotes().isEmpty ? 1 : 0)
        },
                              restart: { [weak self] in self?.leave(.unattended) })
    }

    private func answer(naming name: String,
                        _ make: @MainActor ([SessionRecord]) -> ContentDialog) async -> ContentDialogResult? {
        defer { asked = nil }
        while !endsNothing, let owner = owner(), let root = owner.xamlRoot {
            let dialog = make(model.activeLocalSessions)
            dialog.closeButtonText = L10n.string("Cancel")
            dialog.place(over: root)
            if let operation = try? dialog.showAsync() {
                asked = owner
                log.write("quit: asked, \(name)")
                return (try? await operation.get()) ?? ContentDialogResult.none
            }
            ImageViewer.close(over: root)
            WindowDialogs.cancelQuestion(over: root)
            try? await Task.sleep(for: Self.pause)
        }
        return nil
    }

    private static func dialog(_ title: String, _ message: String) -> ContentDialog {
        let scroller = ScrollViewer()
        scroller.maxHeight = tallest
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.verticalScrollBarVisibility = .auto
        scroller.content = ConversationStyle.prose(message, size: ConversationStyle.calloutSize)
        let dialog = ContentDialog()
        dialog.title = title
        dialog.content = scroller
        return dialog
    }

    private func leave(_ restart: AppUpdateRestart = .none) {
        guard !isLeaving else { return }
        stage = .leaving
        let updates = reopens && updater?.downloaded != nil
        updater?.restart = updates ? .whileWatched : restart
        reopens = reopens && !updates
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
            model.finishSavesBeforeQuit()
            MailAttachmentFiles.removeAll()
            stage = .ended
            onEnd()
        }
    }

    private func end(finished: Bool) {
        ending?.resume(returning: finished)
        ending = nil
    }
}
