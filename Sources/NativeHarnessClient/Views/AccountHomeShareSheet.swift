import SwiftUI

struct AccountHomeShareSheet: View {
    let request: AccountHomeSharing
    let defaultFolder: URL
    let onShare: () -> Void
    let onKeep: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.title)
                .font(.headline)
            Text(request.explanation(defaultFolder: defaultFolder))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: ParitySpace.s12) {
                    ForEach(request.sections, id: \.title) { section($0) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
            if let ownConversations = request.ownConversations(defaultFolder: defaultFolder) {
                Text(ownConversations)
                    .font(.callout).foregroundStyle(.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L10n.string("Cancel"), action: onCancel).keyboardShortcut(MacShortcut.dismiss.binding)
                if let keepAction = request.keepAction {
                    Button(keepAction, action: onKeep)
                }
                if let linkAction = request.linkAction {
                    Button(linkAction, action: onShare)
                        .parityProminentButton()
                        .keyboardShortcut(MacShortcut.confirmDialog.binding)
                }
            }
        }
        .padding(22)
        .frame(width: 520)
    }

    private func section(_ section: AccountHomeSharing.Section) -> some View {
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            Text(section.title).font(.parity(.caption, weight: .semibold, scale: 1))
            Text(section.names.joined(separator: ", "))
                .font(.system(size: 12, design: .monospaced)).fontDesign(nil).foregroundStyle(.secondaryText)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
