import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let yardletMailReference = UTType(exportedAs: "com.zzunkie.yardlet.mail-reference")
    static let yardletMailFavorite = UTType(exportedAs: "com.zzunkie.yardlet.mail-favorite")
}

@MainActor
enum MailDrag {
    static func begin<Item>(_ hold: MailDragHold<Item>, _ item: Item, as type: UTType, grace: Duration = .milliseconds(400),
                            isPressed: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons & 1 == 1 }) -> NSItemProvider {
        let id = hold.begin(item)
        Task {
            while isPressed(), hold.held?.id == id { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: grace)
            hold.end(id)
        }
        let provider = NSItemProvider()
        let token = Data(id.uuidString.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(token, nil)
            return nil
        }
        return provider
    }

    static func token(from provider: NSItemProvider?, as type: UTType) async -> UUID? {
        guard let provider else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data.flatMap { UUID(uuidString: String(decoding: $0, as: UTF8.self)) })
            }
        }
    }

    static func take<Item>(_ hold: MailDragHold<Item>, from provider: NSItemProvider?, as type: UTType,
                           _ perform: @escaping @MainActor (Item) -> Void) -> Bool {
        guard let provider, hold.held != nil else { return false }
        Task {
            if let id = await token(from: provider, as: type), let item = hold.claim(id) { perform(item) }
        }
        return true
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

    private var admits: Bool { window.takes(window.dragging.held?.item, on: place, in: center) }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.yardletMailReference]) }
    func dropEntered(info: DropInfo) { isOver = admits }
    func dropExited(info: DropInfo) { isOver = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: admits ? .move : .forbidden) }

    func performDrop(info: DropInfo) -> Bool {
        isOver = false
        guard admits else { return false }
        return MailDrag.take(window.dragging, from: info.itemProviders(for: [.yardletMailReference]).first,
                             as: .yardletMailReference) { carried in
            if window.drop(carried, on: place, in: center) { window.showsFolders = false }
        }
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
                guard isOver, window.dragging.held != nil else { return }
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
