import SwiftUI

struct GitDiscardReviewSheet: View {
    let request: GitDiscardRequest
    let onCancel: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.string("Discard changes")).font(.title3.weight(.semibold))
            Text(request.workspaceURL.path).font(.caption).foregroundStyle(.secondaryText).textSelection(.enabled)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(request.snapshot.changeableFiles) { file in Text(file.path).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 240)
            Text(L10n.string(
                "Unstaged changes in this list are discarded and its new files are deleted. This can’t be undone."))
                .font(.callout).foregroundStyle(.secondaryText)
            HStack {
                Spacer()
                Button(L10n.string("Cancel"), action: onCancel)
                Button(L10n.string("Discard changes"), role: .destructive, action: onDiscard)
            }
        }.padding(ParitySpace.s20).frame(width: 440)
        .modalKeyboardScope(dismiss: onCancel)
    }
}
