import AppKit
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

struct MailAttachmentList: View {
    let message: MailMessage
    let viewer: MailAttachmentViewer
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let items = viewer.items(of: message)
        VStack(alignment: .leading, spacing: 8) {
            if items.isEmpty {
                SentAttachmentFlow(spacing: 8, alignsTrailing: false) {
                    ForEach(message.attachments) { file in
                        MailAttachmentChip(item: .init(messageID: message.id, file: file), viewer: nil)
                    }
                }
            } else {
                if NewDesign.isOn, viewer.readsFiles {
                    let pictures = items.filter { MailAttachmentFiles.showsPicture($0.file) }
                    let others = items.filter { !MailAttachmentFiles.showsPicture($0.file) }
                    if !pictures.isEmpty { flow(pictures) }
                    if !others.isEmpty { flow(others) }
                } else {
                    flow(items)
                }
                if viewer.readsFiles, items.count > 1 { saveAll(items) }
                if let failure = viewer.saveFailure, viewer.shown == nil {
                    Text(failure)
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.statusBad)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func flow(_ items: [MailAttachmentViewer.Item]) -> some View {
        SentAttachmentFlow(spacing: 8, alignsTrailing: false) {
            ForEach(items) { item in
                if viewer.readsFiles, MailAttachmentFiles.showsPicture(item.file) {
                    MailAttachmentPictureTile(item: item, viewer: viewer)
                } else {
                    MailAttachmentChip(item: item, viewer: viewer.readsFiles ? viewer : nil)
                }
            }
        }
    }

    @ViewBuilder private func saveAll(_ items: [MailAttachmentViewer.Item]) -> some View {
        let button = Button(L10n.string("Save All…")) { MailAttachmentSaving.saveAll(items, viewer: viewer) }
        if NewDesign.isOn {
            button.designButton(.secondary, height: DesignMetrics.small).padding(.top, 4)
        } else {
            button
                .buttonStyle(.plain)
                .font(.parity(.caption, weight: .medium, scale: scale))
                .foregroundStyle(ParityTheme.accentText)
                .parityPointer()
        }
    }
}

struct MailAttachmentChip: View {
    let item: MailAttachmentViewer.Item
    let viewer: MailAttachmentViewer?
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let label = HStack(spacing: 9) {
            MailAttachmentIcon(name: item.file.name, side: 30 * scale)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.file.name)
                    .font(.parity(.caption, weight: .medium, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .truncationMode(.middle)
                Text(MailAttachmentFiles.sizeText(item.file))
                    .font(.parity(.caption, scale: scale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
            }
            .lineLimit(1)
        }
        .padding(6)
        .padding(.trailing, 6)
        .frame(maxWidth: 280, alignment: .leading)
        .background(isHovering ? ParityTheme.fillHover : ParityTheme.hoverFill, in: shape)
        .contentShape(shape)
        .help(item.file.name)
        if let viewer {
            Button { viewer.show(item) } label: { label }
                .buttonStyle(.plain)
                .parityPointer()
                .onHover { isHovering = $0 }
                .mailAttachmentActions(item, viewer: viewer)
                .accessibilityLabel(item.file.name)
                .accessibilityValue(MailAttachmentFiles.sizeText(item.file))
        } else {
            label
        }
    }
}

struct MailAttachmentPictureTile: View {
    let item: MailAttachmentViewer.Item
    let viewer: MailAttachmentViewer
    @State private var picture: NSImage?
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.displayScale) private var displayScale

    static let size = CGSize(width: 156, height: 108)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
        let url = viewer.url(of: item)
        Button { viewer.show(item) } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    shape.fill(ParityTheme.hoverFill)
                    if let picture {
                        Image(nsImage: picture).resizable()
                            .aspectRatio(contentMode: item.file.name.lowercased().hasSuffix(".pdf") ? .fit : .fill)
                            .frame(width: Self.size.width * scale, height: Self.size.height * scale)
                            .clipped()
                    } else {
                        MailAttachmentIcon(name: item.file.name, side: 34 * scale)
                    }
                }
                .frame(width: Self.size.width * scale, height: Self.size.height * scale)
                .clipShape(shape)
                .overlay { shape.strokeBorder(ParityTheme.separator, lineWidth: 1) }
                HStack(spacing: 5) {
                    Text(item.file.name).foregroundStyle(ParityTheme.text).truncationMode(.middle)
                    Text(MailAttachmentFiles.sizeText(item.file)).foregroundStyle(ParityTheme.text2).fixedSize()
                }
                .font(.parity(.caption, scale: scale).monospacedDigit())
                .lineLimit(1)
                .frame(width: Self.size.width * scale, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(item.file.name)
        .mailAttachmentActions(item, viewer: viewer)
        .accessibilityLabel(item.file.name)
        .accessibilityValue(MailAttachmentFiles.sizeText(item.file))
        .onAppear { viewer.showPicture(item) }
        .task(id: url) {
            guard let url else { return }
            picture = await MailAttachmentThumbnail.image(of: url, mimeType: item.file.mimeType, size: Self.size, scale: displayScale)
        }
    }
}

struct MailAttachmentIcon: View {
    let name: String
    let side: CGFloat

    var body: some View {
        Image(nsImage: MailAttachmentThumbnail.icon(for: name))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

enum MailAttachmentThumbnail {
    @MainActor static func icon(for name: String) -> NSImage {
        let kind = (MailAttachmentDownload.safeName(name) as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: kind) ?? .data)
    }

    static func image(of url: URL, mimeType: String, size: CGSize, scale: CGFloat) async -> NSImage? {
        guard !MailHTMLDocument.forbidsQuickLook(url, mimeType: mimeType) else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}

enum MailAttachmentSaving {
    @MainActor static func save(_ item: MailAttachmentViewer.Item, viewer: MailAttachmentViewer) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = MailAttachmentDownload.safeName(item.file.name)
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in _ = await viewer.save(item, to: url) }
        }
    }

    @MainActor static func saveAll(_ items: [MailAttachmentViewer.Item], viewer: MailAttachmentViewer) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.string("Save")
        panel.message = L10n.format("Choose a folder for %lld files.", Int64(items.count))
        panel.begin { response in
            guard response == .OK, let folder = panel.url else { return }
            Task { @MainActor in _ = await viewer.saveAll(items, to: folder) }
        }
    }

    @MainActor static func openElsewhere(_ item: MailAttachmentViewer.Item, viewer: MailAttachmentViewer) {
        Task { @MainActor in
            guard let url = await viewer.file(for: item) else { return }
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor static func dragged(_ item: MailAttachmentViewer.Item, viewer: MailAttachmentViewer) -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = MailAttachmentDownload.safeName(item.file.name)
        let type = UTType(filenameExtension: (MailAttachmentDownload.safeName(item.file.name) as NSString).pathExtension) ?? .data
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { done in
            Task { @MainActor in
                let url = await viewer.file(for: item)
                done(url, false, url == nil ? CocoaError(.fileReadUnknown) : nil)
            }
            return nil
        }
        return provider
    }
}

extension View {
    func mailAttachmentActions(_ item: MailAttachmentViewer.Item, viewer: MailAttachmentViewer) -> some View {
        onDrag { MailAttachmentSaving.dragged(item, viewer: viewer) }
            .contextMenu {
                Button(L10n.string("Open")) { viewer.show(item) }
                Button(L10n.string("Open in Another App")) { MailAttachmentSaving.openElsewhere(item, viewer: viewer) }
                Button(L10n.string("Save…")) { MailAttachmentSaving.save(item, viewer: viewer) }
            }
    }
}
