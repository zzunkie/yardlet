import SwiftUI

struct DiffDesignScopeBar<Pickers: View, Actions: View>: View {
    let files: [DiffFile]
    let scopes: [GitDiffScope]
    @Binding var scope: GitDiffScope
    var showsSecondRow = false
    var showsActions = false
    var onRewind: (() -> Void)? = nil
    @ViewBuilder let pickers: () -> Pickers
    @ViewBuilder let actions: () -> Actions
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            HStack(spacing: ParitySpace.s8) {
                if !files.isEmpty {
                    Text(files.count == 1 ? L10n.string("1 file") : L10n.format("%lld files", Int64(files.count)))
                        .font(.parity(.control, weight: .semibold, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text)
                        .fixedSize()
                    SessionRailInfoChange(additions: files.reduce(0) { $0 + $1.additionCount },
                                          deletions: files.reduce(0) { $0 + $1.deletionCount })
                        .font(.parity(.control, scale: interfaceScale))
                        .fixedSize()
                }
                Spacer(minLength: ParitySpace.s8)
                if let onRewind {
                    Button(L10n.string("Rewind…"), action: onRewind)
                        .designButton(.quiet, height: DesignMetrics.small)
                }
                DesignChoice(label: L10n.string("Review scope"), options: scopes, selection: $scope, title: \.displayName)
                if showsActions {
                    Menu(content: actions) {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .foregroundStyle(ParityTheme.text2)
                    .accessibilityLabel(L10n.string("More"))
                    .help(L10n.string("More"))
                }
            }
            if showsSecondRow {
                HStack(spacing: ParitySpace.s8) {
                    pickers()
                    Spacer(minLength: 0)
                }
                .font(.parity(.control, scale: interfaceScale))
                .controlSize(.small)
            }
        }
        .padding(.horizontal, DesignSidePanelMetrics.scopeSide)
        .padding(.top, DesignSidePanelMetrics.scopeAbove)
        .padding(.bottom, DesignSidePanelMetrics.scopeBelow)
    }
}

struct DiffDesignCard: ViewModifier {
    func body(content: Content) -> some View {
        if NewDesign.isOn {
            content
                .background(ParityTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
                .padding(.horizontal, DesignSidePanelMetrics.filesMargin)
                .padding(.bottom, DesignSidePanelMetrics.filesMargin)
        } else {
            content
        }
    }
}
