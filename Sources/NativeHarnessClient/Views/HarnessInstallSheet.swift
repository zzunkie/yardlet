import AppKit
import SwiftUI

struct HarnessInstallSheet: View {
    struct Request: Identifiable {
        let descriptor: HarnessDescriptor
        let options: [CLIInstallOption]
        var id: HarnessKind { descriptor.id }
    }

    let request: Request
    let onInstall: (CLIInstallOption) -> Void
    let onCancel: () -> Void
    @State private var selectionID: String

    init(request: Request, onInstall: @escaping (CLIInstallOption) -> Void, onCancel: @escaping () -> Void) {
        self.request = request
        self.onInstall = onInstall
        self.onCancel = onCancel
        _selectionID = State(initialValue: request.options.first?.id ?? "")
    }

    private var selection: CLIInstallOption? {
        request.options.first { $0.id == selectionID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: ParitySpace.s12) {
                HarnessLogoView(descriptor: request.descriptor, size: 32)
                Text(L10n.format("Install %@", request.descriptor.displayName)).font(.headline)
            }
            if request.options.isEmpty {
                Text(L10n.format("Install %@ by following its official guide.", request.descriptor.displayName))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L10n.string("Yardlet runs this official command in a terminal here. You can answer its questions there and cancel at any time."))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                if request.options.count > 1 {
                    Picker(L10n.string("Install with"), selection: $selectionID) {
                        ForEach(request.options) { Text($0.title).tag($0.id) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                if let selection {
                    Text(selection.commandText)
                        .font(.system(size: ParityType.caption.size, design: .monospaced)).fontDesign(nil)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(ParitySpace.s12)
                        .background(ParityTheme.input, in: RoundedRectangle(cornerRadius: ParityRadius.row))
                        .overlay { RoundedRectangle(cornerRadius: ParityRadius.row).stroke(ParityTheme.separator) }
                        .accessibilityLabel(L10n.string("Command"))
                        .accessibilityValue(selection.commandText)
                }
            }
            HStack {
                Button(L10n.string("Installation guide")) { FileMenuActions.open(request.descriptor.websiteURL) }
                    .parityPointer()
                Spacer()
                Button(L10n.string("Cancel"), action: onCancel).keyboardShortcut(MacShortcut.dismiss.binding)
                if let selection {
                    Button(L10n.string("Install")) { onInstall(selection) }
                        .parityProminentButton()
                        .keyboardShortcut(MacShortcut.confirmDialog.binding)
                }
            }
        }
        .padding(22)
        .frame(width: 520)
    }
}
