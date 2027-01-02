import Foundation
import UWP
import WinUI

@MainActor
final class MailPrintCover {
    private static let barHeight = 44.0
    private static let keptTime: Duration = .seconds(120)

    let view = Grid()
    var behind: @MainActor () -> FrameworkElement? = { nil }
    var rest: @MainActor (_ inList: Bool) -> Void = { _ in }
    private let center: MailboxCenter
    private let window: MailWindowState
    private let windowHandle: @MainActor () -> UInt64
    private let log: QAEventLog
    private lazy var questions = MailFolderQuestions(center: center, window: window) { [weak self] in self?.behind() }
    private let subject = ComposerParts.label("", size: DesignParts.wordSize, color: WindowsTheme.text, weight: 600)
    private let stage = Grid()
    private lazy var closer = DesignParts.iconButton(
        ConversationStyle.Glyph.cancel, name: L10n.string("Close")) { [weak self] in self?.close() }
    private var shown: (thread: MailThreadKey, page: MailPrintPage)?
    private var kept: KeptKeyboard?
    private var isFromList = false

    init(center: MailboxCenter, window: MailWindowState, windowHandle: @escaping @MainActor () -> UInt64, log: QAEventLog) {
        self.center = center
        self.window = window
        self.windowHandle = windowHandle
        self.log = log
        layOut()
    }

    var isShown: Bool { shown != nil }

    func start(_ way: WindowsMailPrint.Way, fromList: Bool = false) {
        switch way {
        case .paper: preview(fromList: fromList)
        case .pdf: savePDF()
        }
    }

    func follow(_ thread: MailThreadKey?) {
        if let shown, shown.thread != thread { close() }
    }

    func close() {
        leave { page in
            page.close()
            stage.children.clear()
        }
    }

    private func layOut() {
        view.visibility = .collapsed
        view.tabFocusNavigation = .cycle
        view.background = WindowsTheme.canvas.brush
        MailParts.rows(view, [SidebarStyle.pixels(Self.barHeight), SidebarStyle.star])
        let bar = Grid()
        bar.padding = DesignParts.sides(16, 0, 8, 0)
        SidebarStyle.columns(bar, [SidebarStyle.star, SidebarStyle.auto])
        subject.verticalAlignment = .center
        closer.verticalAlignment = .center
        try? Grid.setColumn(closer, 1)
        bar.children.append(subject)
        bar.children.append(closer)
        try? Grid.setRow(stage, 1)
        view.children.append(bar)
        view.children.append(stage)
    }

    private func preview(fromList: Bool) {
        guard shown == nil, let thread = window.printable?.summary.id,
              let document = MailPrintDocument(window, center) else { return }
        let page = MailPrintPage(document), ring = ConversationStyle.spinner(size: 16)
        page.closeDialog = { [weak self] in self?.close() }
        page.ended = { [weak self, weak page] in
            guard let self, let page, self.shown?.page === page else { return }
            self.leave { self.closeLater($0) }
        }
        try? AutomationProperties.setName(ring, L10n.string("Loading…"))
        ring.horizontalAlignment = .center
        ring.verticalAlignment = .center
        subject.text = document.title
        page.view.opacity = 0
        stage.children.clear()
        stage.children.append(page.view)
        stage.children.append(ring)
        kept = KeptKeyboard(in: behind())
        isFromList = fromList
        shown = (thread, page)
        view.visibility = .visible
        WindowKeyboard.give(.programmatic, to: closer)
        log.write("mail print: preparing \(document.sections.count) messages")
        questions.attempt { [weak self, log] in
            do {
                try await page.load()
                ring.visibility = .collapsed
                page.view.opacity = 1
                if let self, KeptKeyboard(in: self.view) != nil { WindowKeyboard.give(.programmatic, to: page.view) }
                try await page.preview()
                log.write("mail print: preview shown")
            } catch {
                guard let self, self.shown?.page === page else { return }
                self.close()
                log.write("mail print: \(QAEventLog.masked(error))")
                throw error
            }
        }
    }

    private func savePDF() {
        guard let document = MailPrintDocument(window, center) else { return }
        questions.attempt { [windowHandle, log] in
            guard let place = await WindowsFolderPicker.chooseSavePlace(
                window: windowHandle(), title: L10n.string("Save"), name: MailAttachmentDownload.safeName(document.title + ".pdf"))
            else { return }
            let page = MailPrintPage(document), parking = WebPageParking()
            defer {
                page.close()
                parking.close()
            }
            parking.opened().children.append(page.view)
            try await page.load()
            let data = try await page.pdf()
            try await WindowsMailPrint.keep(data, at: place)
            log.write("mail print: saved \(data.count) bytes")
        }
    }

    private func leave(_ part: @MainActor (MailPrintPage) -> Void) {
        guard let page = shown?.page else { return }
        let hadKeyboard = page.hasKeyboard || KeptKeyboard(in: view) != nil
        shown = nil
        if hadKeyboard, kept?.restore(in: behind()) != true { rest(isFromList) }
        kept = nil
        view.visibility = .collapsed
        part(page)
        log.write("mail print: closed")
    }

    private func closeLater(_ page: MailPrintPage) {
        Task { [weak self, windowHandle] in
            repeat { try? await Task.sleep(for: Self.keptTime) } while WindowsSight.isHeld(windowHandle())
            page.close()
            if let self, self.shown == nil { self.stage.children.clear() }
        }
    }
}
