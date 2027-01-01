import SwiftUI

struct MailDesignSelection: View {
    let threads: [MailThreadSummary]
    let center: MailboxCenter
    let window: MailWindowState
    @State private var isMoving = false
    @Environment(\.yardletInterfaceScale) private var scale

    static func title(_ count: Int) -> String {
        L10n.counted(count, "%lld conversation selected", "%lld conversations selected")
    }

    var body: some View {
        let keys = threads.map(\.id)
        let menu = MailThreadMenu(threads, role: window.role(in: center), in: center)
        let apply = { (change: MailThreadChange) in window.apply(change, to: keys, in: center) }
        VStack(spacing: 20) {
            Text(Self.title(threads.count))
                .font(.system(size: 22 * scale, weight: .bold))
                .foregroundStyle(ParityTheme.text)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: DesignMailMetrics.choiceCard.width * scale,
                                                   maximum: DesignMailMetrics.choiceCard.width * scale), spacing: 10)], spacing: 10) {
                if menu.notSpam { choice("tray.and.arrow.down", L10n.string("Not spam")) { apply(.notSpam) } }
                if menu.untrashes { choice("arrow.uturn.backward", L10n.string("Put back")) { apply(.untrash) } }
                if menu.archives { choice("archivebox", L10n.string("Archive")) { apply(.archived) } }
                if menu.deletes { choice("trash", L10n.string("Delete")) { apply(.trashed) } }
                if menu.moves {
                    choice("folder", L10n.string("Move")) { isMoving = true }
                        .popover(isPresented: $isMoving, arrowEdge: .bottom) {
                            MailMoveList(keys: keys, center: center, window: window) { isMoving = false }
                        }
                }
                choice(menu.read ? "envelope.open" : "envelope.badge", L10n.string(menu.read ? "Mark as read" : "Mark as unread")) {
                    apply(.read(menu.read))
                }
                if menu.reportsSpam { choice("exclamationmark.octagon", L10n.string("Spam")) { apply(.spam) } }
            }
            .frame(maxWidth: width(menu))
            Button(L10n.string("Cancel selection")) { window.picks.clear() }.designButton(.quiet)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ParityTheme.canvas)
    }

    private func width(_ menu: MailThreadMenu) -> CGFloat {
        let count = [menu.notSpam, menu.untrashes, menu.archives, menu.deletes, menu.moves, true, menu.reportsSpam].filter { $0 }.count
        return CGFloat(count) * (DesignMailMetrics.choiceCard.width * scale + 10)
    }

    private func choice(_ systemName: String, _ title: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 8) {
                Image(systemName: systemName).font(.system(size: 19 * scale)).frame(height: 24 * scale)
                Text(title).font(.parity(.control, weight: .medium, scale: scale)).lineLimit(1)
            }
        }
        .buttonStyle(MailChoiceStyle())
        .accessibilityLabel(title)
    }
}

private struct MailChoiceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false
        @Environment(\.yardletInterfaceScale) private var scale

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            configuration.label
                .foregroundStyle(ParityTheme.text)
                .frame(width: DesignMailMetrics.choiceCard.width * scale, height: DesignMailMetrics.choiceCard.height * scale)
                .background(isHovering ? ParityTheme.fillHover : ParityTheme.card, in: shape)
                .opacity(configuration.isPressed ? DesignButtonMetrics.pressedOpacity : 1)
                .contentShape(shape)
                .parityPointer()
                .onHover { isHovering = $0 }
        }
    }
}
