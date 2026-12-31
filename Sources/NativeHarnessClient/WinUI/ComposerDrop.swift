import Foundation
import UWP
import WinUI

@MainActor
final class ComposerDrop {
    typealias Receiver = @MainActor (WindowsClipboard.Attachment) -> Void

    var receiver: @MainActor () -> Receiver? = { nil }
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

    private func package(in args: DragEventArgs?) -> DataPackageView? {
        guard receiver() != nil, let package = args?.dataView, WindowsClipboard.holdsAttachment(package) else { return nil }
        return package
    }

    private func over(_ args: DragEventArgs?) {
        guard let args, package(in: args) != nil else { return }
        args.acceptedOperation = .copy
        args.handled = true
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
        guard let args, let receive = receiver(), let package = package(in: args) else { return }
        args.acceptedOperation = .copy
        args.handled = true
        let waiting = try? args.getDeferral()
        Task {
            let found = await WindowsClipboard.attachments(in: package)
            try? waiting?.complete()
            if found.isEmpty {
                QAEventLog.shared.write("dropped: nothing to attach")
                WindowsBeep.refuse(L10n.string("What you dropped could not be read, so nothing was attached."),
                                   about: .attaching)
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
