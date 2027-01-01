import SwiftUI

struct MailDesignFavorites: View {
    let center: MailboxCenter
    let window: MailWindowState
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let favorites = MailFavoriteStrip.shown(in: center)
        if !favorites.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    let isAll = window.mailbox == .allInboxes && window.searchResults == nil && window.person == nil
                    MailFavoriteChip(title: L10n.string("All"), isOn: isAll) { window.show(.allInboxes, in: center) }
                    ForEach(favorites) { favorite in chip(favorite, among: favorites) }
                }
                .padding(.leading, SidebarMetrics.rowInset + 5)
                .padding(.trailing, DesignMailMetrics.chipFade)
            }
            .scrollIndicators(.never)
            .frame(height: DesignMailMetrics.chip * scale)
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: DesignMailMetrics.chipFade)
                }
            }
            .padding(.top, 2)
            .padding(.bottom, 9)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.string("Favorites"))
        }
    }

    private func chip(_ favorite: MailFavorite, among favorites: [MailFavorite]) -> some View {
        MailFavoriteChip(title: MailFavoriteStrip.name(of: favorite, in: center),
                         isOn: MailFavoriteStrip.isChosen(favorite, in: window)) {
            MailFavoriteStrip.open(favorite, in: window, center: center)
        }
        .help(favorite.address ?? favorite.accountID.flatMap(center.account)?.address ?? favorite.name)
        .contextMenu {
            Button(L10n.string("Remove from favorites")) { MailFolderDialogs.attempt { try await center.removeFavorite(favorite) } }
            if favorites.count > 1 {
                Divider()
                Button(L10n.string("Move left")) { shift(favorite, by: -1, among: favorites) }.disabled(favorites.first == favorite)
                Button(L10n.string("Move right")) { shift(favorite, by: 1, among: favorites) }.disabled(favorites.last == favorite)
            }
        }
        .onDrag {
            MailDrag.begin(window.draggingFavorite, MailCarriedFavorite(favorite, in: center), as: .yardletMailFavorite)
        } preview: {
            MailFavoriteChip(title: MailFavoriteStrip.name(of: favorite, in: center), isOn: false) {}
        }
        .modifier(MailFavoriteDropTarget(favorite: favorite, center: center, window: window))
    }

    private func shift(_ favorite: MailFavorite, by step: Int, among favorites: [MailFavorite]) {
        guard let index = favorites.firstIndex(of: favorite), favorites.indices.contains(index + step) else { return }
        let target = favorites[index + step].id
        MailFolderDialogs.attempt { try await center.placeFavorite(favorite.id, at: target) }
    }
}

private struct MailFavoriteChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.parity(.caption, weight: isOn ? .semibold : .medium, scale: scale))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isOn ? ParityTheme.primaryActionForeground : ParityTheme.text)
                .padding(.horizontal, 11)
                .frame(height: DesignMailMetrics.chip * scale)
                .background(isOn ? ParityTheme.primaryActionFill : isHovering ? ParityTheme.fillHover : ParityTheme.selectedFill,
                            in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct MailFavoriteDropTarget: ViewModifier {
    let favorite: MailFavorite
    let center: MailboxCenter
    let window: MailWindowState
    @State private var isOver = false

    func body(content: Content) -> some View {
        content
            .overlay { if isOver { Capsule().strokeBorder(ParityTheme.text, lineWidth: 1.5).allowsHitTesting(false) } }
            .onDrop(of: [.yardletMailReference, .yardletMailFavorite],
                    delegate: Delegate(target: self, isOver: $isOver))
    }

    private struct Delegate: DropDelegate {
        let target: MailFavoriteDropTarget
        @Binding var isOver: Bool

        private func admits(_ info: DropInfo) -> Bool {
            if info.hasItemsConforming(to: [.yardletMailFavorite]) {
                return target.window.draggingFavorite.held?.item.fits(target.favorite, in: target.center) == true
            }
            guard let place = target.favorite.selection else { return false }
            return target.window.takes(target.window.dragging.held?.item, on: place, in: target.center)
        }

        func dropEntered(info: DropInfo) { isOver = admits(info) }
        func dropExited(info: DropInfo) { isOver = false }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: admits(info) ? .move : .forbidden) }

        func performDrop(info: DropInfo) -> Bool {
            isOver = false
            guard admits(info) else { return false }
            let center = target.center, window = target.window
            if info.hasItemsConforming(to: [.yardletMailFavorite]) {
                let favorite = target.favorite
                return MailDrag.take(window.draggingFavorite, from: info.itemProviders(for: [.yardletMailFavorite]).first,
                                     as: .yardletMailFavorite) { carried in
                    guard carried.fits(favorite, in: center) else { return }
                    MailFolderDialogs.attempt { try await center.placeFavorite(carried.id, at: favorite.id) }
                }
            }
            guard let place = target.favorite.selection else { return false }
            return MailDrag.take(window.dragging, from: info.itemProviders(for: [.yardletMailReference]).first,
                                 as: .yardletMailReference) { window.drop($0, on: place, in: center) }
        }
    }
}
