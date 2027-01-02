import Foundation
import WinUI

struct MailNextTarget {
    var frame: CGRect
    var radius: Double
    var place: MailboxSelection?
    var favorite: MailFavorite.ID?
    var opener: WindowsMailOpener?
}

@MainActor
final class MailNextDrag {
    nonisolated static let sign = "envelope"

    struct Doors {
        var target: @MainActor (CGPoint, UIElement) -> MailNextTarget?
        var open: @MainActor (WindowsMailOpener) -> Void
        var scroll: @MainActor (CGPoint, UIElement, Double) -> Bool
        var ended: @MainActor () -> Void
    }

    private let questions: MailFolderQuestions
    private let doors: Doors
    private let log: QAEventLog
    private var held: WindowsMailOpener?
    private var holding: Task<Void, Never>?

    private var center: MailboxCenter { questions.center }
    private var window: MailWindowState { questions.window }

    init(questions: MailFolderQuestions, doors: Doors, log: QAEventLog) {
        self.questions = questions
        self.doors = doors
        self.log = log
    }

    func start(of thread: MailThreadSummary) -> TaskDrag.Start {
        let threads = window.targets(of: thread, in: center), carried = window.carry(threads, in: center)
        let title = threads.count > 1 ? WindowsMailList.picked(threads.count)
            : MailText.senders(thread, me: center.account(thread.id.accountID)?.address)
        return start(title, spot: { [weak self] in self?.spot(of: carried, over: $0) }) { [weak self] in
            self?.drop(carried, on: $0)
        }
    }

    func start(of favorite: MailFavorite) -> TaskDrag.Start {
        let carried = MailCarriedFavorite(favorite, in: center), center = center
        func fits(_ place: MailFavorite.ID) -> Bool {
            center.favorites.first { $0.id == place }.map { carried.fits($0, in: center) } ?? false
        }
        return start(MailFavoriteStrip.name(of: favorite, in: center), sign: nil, spot: { target in
            guard let place = target.favorite, fits(place) else { return nil }
            return .init(place: .mail(.favorite(place)), frame: target.frame, shape: .area(radius: target.radius))
        }) { [questions] in
            guard case let .mail(.favorite(place)) = $0, fits(place) else { return }
            questions.attempt { try await center.placeFavorite(carried.id, at: place) }
        }
    }

    private func start(_ title: String, sign: String? = sign, spot: @escaping @MainActor (MailNextTarget) -> TaskDrag.Spot?,
                       drop: @escaping @MainActor (TaskDrag.Place) -> Void) -> TaskDrag.Start {
        let doors = doors
        let inside = TaskDrag.Inside(spot: { [weak self] point, root in
            let target = doors.target(point, root)
            if sign != nil { self?.hold(target?.opener) }
            return target.flatMap(spot)
        }, drop: drop, scroll: doors.scroll, ended: { [weak self] in
            self?.hold(nil)
            doors.ended()
        })
        return .init(subject: nil, preview: .init(title: title, systemName: sign), inside: inside)
    }

    private func spot(of carried: MailCarriedThreads, over target: MailNextTarget) -> TaskDrag.Spot? {
        guard let place = target.place, place.accountID != nil else { return nil }
        let isAdmitted = window.takes(carried, on: place, in: center)
        return .init(place: .mail(.mailbox(place, isAdmitted: isAdmitted)), frame: target.frame,
                     shape: isAdmitted ? .area(radius: target.radius) : .refused(radius: target.radius))
    }

    private func drop(_ carried: MailCarriedThreads, on place: TaskDrag.Place) {
        guard case let .mail(.mailbox(place, _)) = place else { return }
        let role = WindowsMailList.logWords(center.folder(place)?.role), count = carried.origins.keys.count
        guard window.drop(carried, on: place, in: center) else { return log.write("mail list: dropped \(count) on refused") }
        log.write("mail list: dropped \(count) on \(role)")
        window.showsFolders = false
    }

    private func hold(_ opener: WindowsMailOpener?) {
        guard opener != held else { return }
        held = opener
        holding?.cancel()
        holding = opener.map { opener in
            Task { [weak self] in
                try? await Task.sleep(for: WindowsMailOpener.hold)
                guard !Task.isCancelled, let self else { return }
                self.doors.open(opener)
            }
        }
    }
}
