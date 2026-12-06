import AppKit
import SwiftUI

struct SidebarCloudTaskRow: View, @MainActor Equatable {
    let item: SidebarCloudItem
    let onOpen: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.item == rhs.item }

    private var details: String {
        ([item.source, item.stateName, item.detail] as [String?]).compactMap(\.self).joined(separator: " · ")
    }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.sidebarCloudRow)
#endif
        Button(action: onOpen) {
            HStack(spacing: 0) {
                SidebarRowLeading {
                    HarnessIdentityIcon(harness: .codex, size: SidebarMetrics.nestedIconSize * interfaceScale)
                }
                Text(item.title)
                    .font(.system(size: 13 * interfaceScale))
                    .lineLimit(1)
                Spacer(minLength: 3)
                SidebarRowTrailingItemsView(items: SidebarTaskIndicatorProjection.trailingItems(status: item.status))
            }
            .padding(.trailing, SidebarMetrics.rowTrailingPadding)
            .frame(height: SidebarMetrics.rowHeight * interfaceScale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .background(isHovering ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
        .onRestingHover { isHovering = $0 }
        .help(details)
        .accessibilityLabel("\(item.title), Codex")
        .accessibilityValue(details)
        .contextMenu {
            if let url = item.url {
                Button(L10n.string("Open in default browser"), action: onOpen)
                Button(L10n.string("Copy link")) {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(url.absoluteString, forType: .string)
                }
            }
        }
    }
}
