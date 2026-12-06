import AppKit
import SwiftUI

struct BrowserCommentChip: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let comment: BrowserComment
    var onMarkedUp: ((URL) -> Void)?
    let onRemove: () -> Void

    static func title(count: Int) -> String { BrowserComment.countTitle(count) }

    static func label(_ comment: BrowserComment) -> String {
        guard let host = URL(string: comment.pageURL)?.host(), !host.isEmpty else { return comment.target }
        return "\(comment.target) · \(host)"
    }

    static func tooltip(_ comment: BrowserComment) -> String {
        [comment.target, comment.selector, comment.pageURL].joined(separator: "\n")
    }

    var body: some View {
        if let image = comment.image {
            HStack(spacing: 6) {
                ComposerImageChip(url: image, name: comment.target, onMarkup: markup(image), onRemove: onRemove)
                Text(Self.label(comment))
                    .font(.yardlet(.caption2, scale: interfaceScale))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: 160, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .help(Self.tooltip(comment))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.string("Picked element"))
            .accessibilityValue(Self.label(comment))
        } else {
            ComposerLabelChip(symbol: "cursorarrow.rays", label: Self.label(comment), onRemove: onRemove)
                .help(Self.tooltip(comment))
        }
    }

    private func markup(_ image: URL) -> (() -> Void)? {
        guard let onMarkedUp else { return nil }
        return { ImageMarkupPresenter.open(image, nil, onMarkedUp) }
    }
}
