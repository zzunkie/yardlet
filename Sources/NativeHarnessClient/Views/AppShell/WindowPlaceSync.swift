import SwiftUI

struct WindowPlaceSync: ViewModifier {
    @Binding var own: SplitStore?
    let windows: SplitWindows
    let mail: MailWindowState
    let mailbox: MailboxCenter
    let notes: NoteBook
    let bots: BotCenter?
    @Environment(\.appearsActive) private var appearsActive

    func body(content: Content) -> some View {
        content
            .onAppear { if own == nil { own = windows.claim() } }
            .onDisappear {
                guard let own else { return }
                self.own = nil
                windows.release(own)
            }
            .onChange(of: appearsActive, initial: true) { _, active in
                guard active, let own else { return }
                windows.use(own)
                adopt(bots?.screen)
            }
            .onChange(of: own?.selection, initial: true) { _, _ in show() }
            .task(id: MailWait(item: own?.selection, accounts: mailbox.accounts.map(\.id))) { showMail() }
            .onChange(of: mail.selection) { _, thread in follow(thread) }
            .onChange(of: bots?.screen) { _, screen in if appearsActive { adopt(screen) } }
    }

    private func show() {
        switch own?.selection {
        case let .notes(name?): if notes.selection != name { notes.open(name) }
        case let .bot(id): if let bots, bots.rows[id] == nil { bots.prepareChat(id) }
        default: break
        }
        showMail()
    }

    private func showMail() {
        guard case let .mail(thread?) = own?.selection, thread != mail.selection,
              mailbox.account(thread.accountID) != nil else { return }
        mail.select(thread, in: mailbox)
    }

    private func follow(_ thread: MailThreadKey?) {
        guard let own, case let .mail(shown) = own.selection, let thread, thread != shown else { return }
        own.activate(.mail(thread))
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
                           notes: NoteBook, bots: BotCenter?) -> some View {
        if NewDesign.isOn {
            modifier(WindowPlaceSync(own: own, windows: windows, mail: mail, mailbox: mailbox, notes: notes, bots: bots))
        } else {
            self
        }
    }
}
