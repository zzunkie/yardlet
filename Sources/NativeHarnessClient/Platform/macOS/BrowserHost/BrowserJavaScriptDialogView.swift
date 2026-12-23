import SwiftUI

struct BrowserJavaScriptDialogView: View {
    let dialog: BrowserJavaScriptDialog
    @Bindable var controller: BrowserHostPaneController
    @FocusState private var focus: Field?

    private enum Field { case text, buttons }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.08)
                .contentShape(Rectangle())
                .onTapGesture {}
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Text(BrowserPanelText.dialogTitle(dialog))
                    .font(.headline)
                Text(BrowserPanelText.dialogMessage(dialog))
                    .font(.callout)
                    .lineLimit(16)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if dialog.kind == .prompt {
                    TextField("", text: $controller.dialogText)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .text)
                        .onSubmit { controller.answerJavaScriptDialog(accept: true) }
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    if dialog.kind != .alert {
                        Button(L10n.string("Cancel")) { controller.answerJavaScriptDialog(accept: false) }
                            .parityPointer()
                    }
                    Button(BrowserPanelText.dialogAccept(dialog)) { controller.answerJavaScriptDialog(accept: true) }
                        .parityProminentButton()
                        .parityPointer()
                }
            }
            .padding(16)
            .frame(maxWidth: 420, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(ParityTheme.separator) }
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
            .focusable(dialog.kind != .prompt)
            .focusEffectDisabled()
            .focused($focus, equals: .buttons)
            .onMacKeyPress(.confirmDialog) {
                controller.answerJavaScriptDialog(accept: true)
                return .handled
            }
            .onMacShortcutExit { controller.answerJavaScriptDialog(accept: dialog.kind == .alert) }
            .padding(.top, 24)
            .padding(.horizontal, 16)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
        .onAppear {
            if controller.dialogTakesKeyboard { focus = dialog.kind == .prompt ? .text : .buttons }
        }
    }
}
