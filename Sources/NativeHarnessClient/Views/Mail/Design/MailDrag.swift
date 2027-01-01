import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let yardletMailReference = UTType(exportedAs: "com.zzunkie.yardlet.mail-reference")
    static let yardletMailFavorite = UTType(exportedAs: "com.zzunkie.yardlet.mail-favorite")
}

enum MailDrag {
    static func provider(_ type: UTType = .yardletMailReference, _ text: String = "") -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(text.utf8), nil)
            return nil
        }
        return provider
    }
}

struct MailDragPreview: View {
    let title: String
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "envelope").fontWeight(.medium)
            Text(title).fontWeight(.semibold).lineLimit(1)
        }
        .font(.parity(.control, scale: scale))
        .foregroundStyle(ParityTheme.text)
        .padding(.horizontal, 13)
        .frame(height: 38 * scale)
        .background(ParityTheme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct MailFolderDrop: DropDelegate {
    let place: MailboxSelection
    let center: MailboxCenter
    let window: MailWindowState
    @Binding var isOver: Bool

    private var admits: Bool { MailDrop.admits(window.dragging, into: place, from: window.mailbox, in: center) }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.yardletMailReference]) }
    func dropEntered(info: DropInfo) { isOver = admits }
    func dropExited(info: DropInfo) { isOver = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: admits ? .move : .forbidden) }

    func performDrop(info: DropInfo) -> Bool {
        isOver = false
        let keys = window.dragging
        window.dragging = []
        guard window.drop(keys, on: place, in: center) else { return false }
        window.showsFolders = false
        return true
    }
}

private struct MailSpringOpening: ViewModifier {
    let window: MailWindowState
    let open: () -> Void
    @State private var isOver = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.yardletMailReference], isTargeted: $isOver) { _ in false }
            .task(id: isOver) {
                guard isOver, !window.dragging.isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(450))
                if !Task.isCancelled { open() }
            }
    }
}

extension View {
    func mailSpringOpens(_ window: MailWindowState, _ open: @escaping () -> Void) -> some View {
        modifier(MailSpringOpening(window: window, open: open))
    }
}
