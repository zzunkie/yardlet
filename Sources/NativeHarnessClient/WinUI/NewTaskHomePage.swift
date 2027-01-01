import Foundation
import UWP
import WinUI

@MainActor
protocol NewTaskHomePage: AnyObject {
    var view: Grid { get }
    var projects: StackPanel { get }
    var bottom: StackPanel { get }
    var composerWidth: Double { get }
    var onAction: (NewTaskHomeAction) -> Void { get set }
    var onRedraw: () -> Void { get set }
    var onReturnToBox: () -> Bool { get set }

    func followTab(from box: TextBox)
    func enterLists(at id: UUID?) -> Bool
    func reset()
    func hide()
    func moment(_ now: Date) -> Date
    func read(_ activity: NewTaskHomeActivity, hasProjects: Bool, place: NewTaskHomeFrame.Place, replyTaskID: UUID?,
              conditions: [NewTaskHomeNotice], mail: [MailThreadSummary], calendar: DeskCalendar?) -> NewTaskHomeFrame.Reading
    func show(_ reading: NewTaskHomeFrame.Reading)
}

extension NewTaskHomePage {
    func enterLists() -> Bool { enterLists(at: nil) }
    func moment(_ now: Date) -> Date { now }
}

@MainActor
enum NewTaskHomePages {
    static func make(pullRequests: TaskPullRequestMonitor?, readsFolders: Bool = true, log: QAEventLog) -> any NewTaskHomePage {
        guard NewDesign.shows(.home) else {
            return NewTaskHomeFrame(pullRequests: pullRequests, readsFolders: readsFolders, log: log)
        }
        return DesignHomePane(pullRequests: pullRequests, readsFolders: readsFolders, log: log)
    }
}

extension NewTaskHomeFrame.Place {
    @MainActor
    func folderRows(_ activity: NewTaskHomeActivity, pullRequests: TaskPullRequestMonitor?) -> [NewTaskFolderRow] {
        NewTaskHomeListsProjection.folderRows(
            folder: folder, startsChat: startsChat,
            isInRepository: isInRepository, startsInNewWorktree: startsInNewWorktree,
            git: git, sessions: activity.sessions, details: activity.details, shellBusy: activity.shellBusy,
            pullRequest: activity.pullRequest ?? { pullRequests?.pullRequest(for: $0) })
            .filter(\.isOfferedOnHome).prefix(NewTaskHomeListsLayout.folderLines).map { $0 }
    }
}

@MainActor
final class HomeTabKeys {
    var onReturnToBox: () -> Bool = { false }
    private var turn = HomeTabTurn()
    private var listsHaveKeyboard = false

    func follow(from box: TextBox) {
        var comesByTab = false
        box.gettingFocus.addHandler { _, args in comesByTab = args?.direction == .next || args?.direction == .previous }
        box.gotFocus.addHandler { [weak self] _, _ in
            self?.turn.boxTookKeyboard(byTab: comesByTab)
            comesByTab = false
        }
        box.textChanged.addHandler { [weak self] _, _ in self?.turn.typed() }
    }

    func enter(_ rows: () -> [WinUI.Control?]) -> Bool {
        guard turn.goesToLists else { return false }
        for next in rows().compactMap({ $0 }) where (try? next.focus(.keyboard)) == true {
            turn.enteredLists()
            return true
        }
        return false
    }

    func follow(in part: FrameworkElement) {
        part.gotFocus.addHandler { [weak self] _, _ in self?.listsHaveKeyboard = true }
        part.lostFocus.addHandler { [weak self] _, _ in
            self?.listsHaveKeyboard = false
            Task { @MainActor in
                if let self, !self.listsHaveKeyboard { self.turn.leftLists() }
            }
        }
        part.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, !args.keyStatus.wasKeyDown, self.turn.isInLists,
                  TaskKeys.chord(args.key) == WindowsKeyChord(WindowsKeyChord.tab) else { return }
            self.turn.returnsToBox()
            args.handled = self.onReturnToBox()
            if !args.handled { self.turn.boxRefused() }
        }
    }
}
