import SwiftUI

struct NotesSidebarPlaceholder: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            Text(L10n.string("Recent"))
                .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .accessibilityAddTraits(.isHeader)
            Text(L10n.string("No notes yet"))
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .padding(.top, ParitySpace.s4)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, SidebarMetrics.rowInset + 9)
        .padding(.top, ParitySpace.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct NotesPlaceholder: View {
    let titleBar: AnyView
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            VStack(spacing: ParitySpace.s8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 22 * interfaceScale, weight: .regular))
                    .foregroundStyle(ParityTheme.text2)
                    .accessibilityHidden(true)
                Text(L10n.string("No notes yet"))
                    .font(.parity(.body, weight: .medium, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(ParityTheme.canvas)
    }
}
