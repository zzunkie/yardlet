import AppKit
import SwiftUI

struct CodexMCPResultContent: View {
    let projection: CodexMCPResultProjection

    @Environment(\.openImageViewer) private var openImageViewer
    @Environment(\.pauseTranscriptFollowing) private var pauseFollowing

    var body: some View {
        if !projection.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                let images = projection.previewImages
                ForEach(projection.blocks) { block in
                    switch block {
                    case let .text(_, text):
                        CodexBoundedOutput(text: text)
                    case let .image(id, data, _):
                        let key = CodexMCPResultProjection.previewKey(block: id, data: data)
                        if let index = images.firstIndex(where: { $0.key == key }) {
                            ConversationToolImageTile(image: images[index], isOneOfSeveral: images.count > 1) {
                                ConversationToolImage.open(images, at: index, viewer: openImageViewer,
                                                           pauseFollowing: pauseFollowing)
                            }
                        }
                    case let .resourceLink(_, link):
                        CodexMCPResultLink(link: link)
                    }
                }
            }
        }
    }
}

private struct CodexMCPResultLink: View {
    let link: CodexMCPResultProjection.ResourceLink

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.openURL) private var openURL

    var body: some View {
        let url = link.openableURL
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: url?.isFileURL == true ? "doc" : "link")
                .font(.system(size: 11 * interfaceScale))
                .foregroundStyle(ConversationDesign.secondary)
                .frame(width: 14 * interfaceScale)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let url {
                        Button { openURL(url) } label: {
                            Text(verbatim: link.label)
                                .foregroundStyle(ParityTheme.accentText)
                                .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                        .parityPointer()
                        .help(link.uri)
                        .accessibilityLabel(L10n.format("Open %@", link.label))
                        .conversationLinkMenu(url, text: link.label)
                    } else {
                        Text(verbatim: link.label)
                            .textSelection(.enabled)
                    }
                    if let mimeType = link.mimeType {
                        Text(verbatim: mimeType)
                            .font(.system(size: 11 * interfaceScale))
                            .foregroundStyle(ConversationDesign.tertiary)
                            .lineLimit(1)
                    }
                }
                .font(.system(size: 12.5 * interfaceScale, weight: .medium))
                if let description = link.description {
                    Text(verbatim: description)
                        .font(.system(size: 12 * interfaceScale))
                        .foregroundStyle(ConversationDesign.secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
                if link.uri != link.label, !link.uri.isEmpty {
                    Text(verbatim: link.uri)
                        .font(.system(size: 11 * interfaceScale, design: .monospaced)).fontDesign(nil)
                        .foregroundStyle(ConversationDesign.secondary)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
    }
}
