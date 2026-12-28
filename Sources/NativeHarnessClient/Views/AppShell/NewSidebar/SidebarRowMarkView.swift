import SwiftUI

struct SidebarRowMarkView: View {
    let mark: SidebarRowMark?
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        if let mark {
            content(mark)
                .fixedSize()
                .padding(.leading, ParitySpace.s4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(mark.title)
        }
    }

    @ViewBuilder
    private func content(_ mark: SidebarRowMark) -> some View {
        switch mark {
        case .needsAnswer:
            Text(mark.title)
                .font(.parity(.caption, weight: .semibold, scale: interfaceScale))
                .foregroundStyle(ParityTheme.accent)
        case .blocked:
            Text(mark.title)
                .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
        case .newReply:
            Circle()
                .fill(ParityTheme.accent)
                .frame(width: 7 * interfaceScale, height: 7 * interfaceScale)
                .padding(.trailing, 2)
        case .running:
            DesignSpinner(size: 11 * interfaceScale, label: mark.title)
                .padding(.trailing, 1)
        }
    }
}
