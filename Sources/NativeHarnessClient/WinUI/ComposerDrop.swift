import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ComposerDrop {
    typealias Receiver = @MainActor (WindowsClipboard.Attachment) -> Void

    var receiver: @MainActor () -> Receiver? = { nil }
    var words: (box: @MainActor () -> UIElement?, put: @MainActor () -> DroppedWords.Put?) = ({ nil }, { nil })
    var attaching: @MainActor () -> WorkUnderWay? = { nil }
    var turn = 0
    private let cover = Grid()
    private var leaving: Task<Void, Never>?
    private var isOver = false

    init(on card: Grid) {
        let fill = Border()
        fill.background = WindowsTheme.input.brush
        fill.opacity = 0.92
        fill.cornerRadius = ComposerParts.corners(WindowsTheme.composerCornerRadius)
        let edge = Border()
        edge.borderBrush = WindowsTheme.accent.brush
        edge.borderThickness = Thickness(left: 1.5, top: 1.5, right: 1.5, bottom: 1.5)
        edge.cornerRadius = ComposerParts.corners(WindowsTheme.composerCornerRadius)
        let words = ComposerParts.label(L10n.string("Drop to attach"), size: 13, weight: 500)
        words.foreground = WindowsTheme.accentText.brush
        words.horizontalAlignment = .center
        words.verticalAlignment = .center
        edge.child = words
        cover.children.append(fill)
        cover.children.append(edge)
        cover.visibility = .collapsed
        cover.allowDrop = true
        card.allowDrop = true
        card.dragEnter.addHandler { [weak self] _, args in self?.over(args) }
        card.dragOver.addHandler { [weak self] _, args in self?.over(args) }
        card.dragLeave.addHandler { [weak self] _, _ in self?.left() }
        card.drop.addHandler { [weak self] _, args in self?.dropped(args) }
    }

    func place(in card: Grid) {
        card.children.append(cover)
    }

    private func over(_ args: DragEventArgs?) {
        guard let args, let package = args.dataView, receiver() != nil else {
            _ = DroppedWords.offer(args, to: words.put())
            return
        }
        let isAttachment = WindowsClipboard.holdsAttachment(package)
        guard isAttachment || WindowsClipboard.mayBeEither(package) else {
            _ = DroppedWords.offer(args, to: words.put())
            return
        }
        args.acceptedOperation = .copy
        args.handled = true
        guard isAttachment else { return }
        leaving?.cancel()
        leaving = nil
        show(true)
    }

    private func left() {
        leaving?.cancel()
        leaving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            if !Task.isCancelled { self?.show(false) }
        }
    }

    private func dropped(_ args: DragEventArgs?) {
        leaving?.cancel()
        show(false)
        guard let args, let package = args.dataView, let receive = receiver(),
              WindowsClipboard.holdsAttachment(package) || WindowsClipboard.mayBeEither(package) else {
            return DroppedWords.drop(args, on: words.box(), into: wordsOfThisTurn())
        }
        args.acceptedOperation = .copy
        args.handled = true
        let place = words.box().flatMap { DroppedWords.place(of: args, in: $0) }
        take(package, at: place, for: receive, until: try? args.getDeferral())
    }

    private func wordsOfThisTurn() -> @MainActor () -> DroppedWords.Put? {
        let turn = turn
        return { [weak self] in
            guard let self, self.turn == turn else { return nil }
            return words.put()
        }
    }

    private func take(_ package: DataPackageView, at place: Point?, for receive: @escaping Receiver,
                      until waiting: DragOperationDeferral?) {
        let put = wordsOfThisTurn(), attaching = attaching(), reading = attaching?.begin()
        Task {
            let found = await WindowsClipboard.attachments(in: package)
            let dropped = found.isEmpty && WindowsClipboard.holdsWords(package) ? await WindowsClipboard.words(in: package) : nil
            try? waiting?.complete()
            if let attaching, let reading, !attaching.holds(reading) { return }
            defer { if let reading { attaching?.end(reading, succeeded: dropped != nil || found.contains(where: \.isReadable)) } }
            if let dropped {
                DroppedWords.give(dropped, at: place, to: put())
            } else if found.isEmpty {
                QAEventLog.shared.write("dropped: nothing to attach")
                DroppedWords.refuse()
            } else {
                LocalRefusals.shared.clear(.attaching)
            }
            for part in found { receive(part) }
        }
    }

    private func show(_ isOver: Bool) {
        guard isOver != self.isOver else { return }
        self.isOver = isOver
        cover.visibility = isOver ? .visible : .collapsed
        QAEventLog.shared.write("message box: \(isOver ? "drop to attach" : "no drop")")
    }
}
