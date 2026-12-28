import SwiftUI

struct BrowserPermissionBar: View {
    let text: String
    let answer: (BrowserPermissionResult) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised").foregroundStyle(.secondaryText)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(L10n.string("Block")) { answer(.block) }
                .controlSize(.small)
            Button(L10n.string("Allow")) { answer(.allow) }
                .controlSize(.small)
            ParityIconButton(systemName: "xmark", help: L10n.string("Close")) { answer(.dismiss) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
        .accessibilityElement(children: .contain)
    }
}
