import AppKit
import SwiftUI

struct BrowserCommentChip: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let comment: BrowserComment
    var onMarkedUp: ((URL) -> Void)?
    let onRemove: () -> Void

    static func title(count: Int) -> String { BrowserComment.countTitle(count) }

    var body: some View {
        if let image = comment.image {
            HStack(spacing: 6) {
                ComposerImageChip(url: image, name: comment.target, onMarkup: markup(image), onRemove: onRemove)
                Text(comment.chipLabel)
                    .font(.yardlet(.caption2, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .lineLimit(2)
                    .frame(maxWidth: 160, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help(comment.chipHelp)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.string("Picked element"))
            .accessibilityValue(comment.chipLabel)
        } else {
            ComposerLabelChip(symbol: "cursorarrow.rays", label: comment.chipLabel, onRemove: onRemove)
                .help(comment.chipHelp)
        }
    }

    private func markup(_ image: URL) -> (() -> Void)? {
        guard let onMarkedUp else { return nil }
        return { ImageMarkupPresenter.open(image, nil, onMarkedUp) }
    }
}
