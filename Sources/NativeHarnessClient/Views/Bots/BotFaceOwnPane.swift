import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BotFaceOwnPane: View {
    @Binding var image: CGImage?
    @Binding var crop: BotFaceCrop
    @State private var isTargeted = false
    @State private var refused = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    static let types: [UTType] = [.png, .jpeg]

    var body: some View {
        Group {
            if let image {
                HStack(alignment: .top, spacing: 14) {
                    BotFaceCropFrame(image: image, crop: $crop, side: 132 * interfaceScale)
                    VStack(alignment: .leading, spacing: 9) {
                        Text(L10n.string("Move the circle to choose the small face shown in lists."))
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(ParityTheme.text2)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(L10n.string("Choose another file…"), action: choose).designButton(.secondary, height: 28)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                well
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in take(url) }
            }
            return true
        }
    }

    private var well: some View {
        VStack(spacing: 8) {
            Text(L10n.string("Drop a picture here"))
                .font(.parity(.control, weight: .medium, scale: interfaceScale))
            Text(refused ? L10n.string("That file is not a PNG or JPEG picture.")
                 : L10n.string("PNG or JPEG. Cropped to a square or circle."))
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(refused ? ParityTheme.statusBad : ParityTheme.text2)
            Button(L10n.string("Choose file…"), action: choose).designButton(.secondary, height: 28).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isTargeted ? ParityTheme.selectedFill : ParityTheme.well, in: .rect(cornerRadius: 12, style: .continuous))
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.types
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        take(url)
    }

    private func take(_ url: URL) {
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        guard Self.types.contains(where: { type?.conforms(to: $0) == true }),
              let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= BotFaceMedia.largestUpload,
              let data = try? Data(contentsOf: url),
              let fitted = BotFaceImageScaler().fitted(data, longestSide: BotFaceMedia.fullSide),
              let picture = BotCreaturePaint.load(fitted) else {
            refused = true
            return
        }
        refused = false
        image = picture
        crop = .face
    }
}
