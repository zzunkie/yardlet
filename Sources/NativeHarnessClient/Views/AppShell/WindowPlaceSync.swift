import SwiftUI

struct WindowPlaceSync: ViewModifier {
    @Binding var own: SplitStore?
    let windows: SplitWindows
    let mail: MailWindowState
    let mailbox: MailboxCenter
    let notes: NoteBook
    let bots: BotCenter?
    let leaving: (SplitStore) -> Void
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .onAppear(perform: claim)
            .onDisappear {
                guard let own else { return }
                self.own = nil
                leaving(own)
                windows.release(own)
            }
            .onChange(of: appearsActive, initial: true) { _, active in
                guard active, let own else { return }
                windows.use(own)
                bots?.activeWindow = own.id
                adopt(bots?.screen)
            }
            .onChange(of: bots.map(ObjectIdentifier.init)) { _, _ in connectBots() }
            .onChange(of: own?.selection, initial: true) { _, _ in show() }
            .task(id: MailWait(item: own?.selection, accounts: mailbox.accounts.map(\.id))) { showMail() }
            .onChange(of: mail.selection) { _, thread in follow(thread) }
            .onChange(of: mail.moved) { _, move in
                guard let move else { return }
                windows.replace(.mail(move.from), with: .mail(move.to))
            }
            .onChange(of: notes.selection) { _, name in followNote(name) }
            .onChange(of: notes.moved) { _, move in
                guard let move else { return }
                windows.replace(.notes(move.from), with: .notes(move.to))
            }
            .onChange(of: bots?.screen) { _, screen in if appearsActive { adopt(screen) } }
    }

    private func claim() {
        guard own == nil else { return }
        own = windows.claim()
        connectBots()
        DispatchQueue.main.async {
            for _ in 0..<windows.takeUnclaimedWindows() { openWindow(id: "main") }
        }
    }

    private func connectBots() {
        guard let bots, let own else { return }
        bots.isShowing = { [weak windows] id in windows?.shows(.bot(id)) ?? false }
        bots.onForget = { [weak windows] id in windows?.replace(.bot(id), with: nil) }
        if appearsActive {
            bots.activeWindow = own.id
            adopt(bots.screen)
        }
        show()
    }

    private func show() {
        switch own?.selection {
        case let .notes(name?): if notes.selection != name { notes.open(name) }
        case .notes(nil): if notes.selection != nil { notes.close() }
        case let .bot(id):
            guard let bots else { break }
            if bots.rows[id] == nil { bots.prepareChat(id) } else { bots.markRead(id) }
        default: break
        }
        showMail()
    }

    private func showMail() {
        guard case let .mail(thread) = own?.selection, thread != mail.selection else { return }
        if let thread, mailbox.account(thread.accountID) == nil { return }
        mail.select(thread, in: mailbox)
    }

    private func follow(_ thread: MailThreadKey?) {
        guard let own, case let .mail(shown) = own.selection, let thread, thread != shown,
              mail.moved.map({ $0.from != shown || $0.to != thread }) ?? true else { return }
        own.activate(.mail(thread))
    }

    private func followNote(_ name: String?) {
        guard let own, case let .notes(shown) = own.selection, let name, name != shown,
              notes.moved.map({ $0.from != shown || $0.to != name }) ?? true else { return }
        own.activate(.notes(name))
    }

    private func adopt(_ screen: BotScreen?) {
        guard case let .chat(id) = screen, let own, let bots else { return }
        bots.screen = nil
        own.activate(.bot(id))
    }
}

private struct MailWait: Hashable {
    let item: WindowItem?
    let accounts: [UUID]
}

extension View {
    @ViewBuilder
    func syncsWindowPlaces(own: Binding<SplitStore?>, windows: SplitWindows, mail: MailWindowState, mailbox: MailboxCenter,
                           notes: NoteBook, bots: BotCenter?, leaving: @escaping (SplitStore) -> Void) -> some View {
        if NewDesign.isOn {
            modifier(WindowPlaceSync(own: own, windows: windows, mail: mail, mailbox: mailbox, notes: notes, bots: bots,
                                     leaving: leaving))
        } else {
            self
        }
    }
}
