import AppKit
import AVFoundation
import AVKit
import Markdown
import SwiftUI
import UniformTypeIdentifiers

enum TranscriptPictureTarget: Equatable {
    case image(URL)
    case movie(URL)
    case audio(URL)
    case file(URL)
    case web(URL)
    case none

    init(_ source: String, workspace: URL?) {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("data:") {
            guard trimmed.lowercased().hasPrefix("data:image/"), let url = URL(string: trimmed) else { self = .none; return }
            self = .image(url)
            return
        }
        guard let url = Self.linkURL(trimmed) else { self = .none; return }
        let file: URL
        switch url.scheme?.lowercased() {
        case "http", "https":
            self = .web(url)
            return
        case "file":
            guard ["", "localhost"].contains(url.host()?.lowercased() ?? "") else { self = .none; return }
            file = URL(filePath: url.path(percentEncoded: false))
        case nil:
            let path = url.path(percentEncoded: false)
            if PathRules.current.isAbsolute(path) {
                file = URL(filePath: path)
            } else if path.hasPrefix("~/") {
                file = FileManager.default.homeDirectoryForCurrentUser.appending(path: String(path.dropFirst(2)))
            } else if let workspace, !path.isEmpty {
                file = workspace.appending(path: path)
            } else {
                self = .none
                return
            }
        default:
            self = .none
            return
        }
        let standardized = file.standardizedFileURL
        let type = UTType(filenameExtension: standardized.pathExtension)
        if type?.conforms(to: .image) == true {
            self = .image(standardized)
        } else if type?.conforms(to: .movie) == true {
            self = .movie(standardized)
        } else if type?.conforms(to: .audio) == true {
            self = .audio(standardized)
        } else {
            self = .file(standardized)
        }
    }

    var isLocalFile: Bool {
        switch self {
        case let .image(url), let .movie(url), let .audio(url), let .file(url): url.isFileURL
        case .web, .none: false
        }
    }

    var isImage: Bool {
        if case .image = self { return true }
        return false
    }

    var scales: Bool {
        switch self {
        case .image, .movie: true
        case .audio, .file, .web, .none: false
        }
    }

    static func linkURL(_ source: String) -> URL? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let escaped = trimmed.replacingOccurrences(of: "%(?![0-9A-Fa-f]{2})", with: "%25", options: .regularExpression)
        guard let encoded = escaped.addingPercentEncoding(withAllowedCharacters: linkCharacters) else { return nil }
        return URL(string: encoded)
    }

    private static let linkCharacters = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
}

struct TranscriptMarkdownPictures: View {
    let pictures: [TranscriptMarkdownPicture]
    let fullSource: String
    let dialect: TranscriptMarkdownDialect

    @Environment(\.transcriptWorkspaceURL) private var workspaceURL
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.openImageViewer) private var openImageViewer
    @Environment(\.pauseTranscriptFollowing) private var pauseFollowing
    @Environment(\.transcriptWebImages) private var webImages
    @Environment(\.workspaceMarkdownDocument) private var fileMarkdown
    @Environment(\.remoteMarkdownImages) private var remoteImages

    static let maximumHeight: CGFloat = 480
    static let maximumHeightOfSeveral: CGFloat = 240
    static let minimumRowHeight: CGFloat = 140

    var body: some View {
        let isOneOfSeveral = pictures.count > 1
        TranscriptPictureRows(spacing: 8,
                              maximumHeight: (isOneOfSeveral ? Self.maximumHeightOfSeveral : Self.maximumHeight) * interfaceScale,
                              minimumHeight: Self.minimumRowHeight * interfaceScale) {
            ForEach(Array(pictures.enumerated()), id: \.offset) { _, picture in
                if let remoteImages, let url = TranscriptPictureTarget.linkURL(picture.source), url.scheme == nil {
                    RemoteMarkdownPicture(picture: picture, source: url, isOneOfSeveral: isOneOfSeveral,
                                          load: remoteImages.load)
                } else {
                    let target = TranscriptPictureTarget(picture.source, workspace: workspaceURL)
                    let shown = remoteImages != nil && target.isLocalFile ? .none : target
                    TranscriptMarkdownPictureView(picture: picture, target: shown,
                                                  isOneOfSeveral: isOneOfSeveral) { url in open(url) }
                        .layoutValue(key: TranscriptPictureRows.Scales.self, value: shown.scales)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func open(_ url: URL) {
        let blocks = fileMarkdown?.blocks ?? TranscriptMarkdownDocument(fullSource, dialect: dialect).blocks
        let items = Self.images(in: blocks, workspace: workspaceURL, webImages: webImages,
                                allowsLocalFiles: remoteImages == nil)
        guard let index = items.firstIndex(where: { $0.url == url }) else { return }
        pauseFollowing()
        openImageViewer(ImageViewerRequest(
            items: items.map { ImageViewerItem(name: $0.name, source: .url($0.url)) }, index: index))
    }

    @MainActor
    static func images(in source: String, dialect: TranscriptMarkdownDialect, workspace: URL?,
                       webImages: TranscriptWebImages? = nil) -> [(name: String, url: URL)] {
        images(in: TranscriptMarkdownDocument(source, dialect: dialect).blocks, workspace: workspace, webImages: webImages)
    }

    @MainActor
    private static func images(in blocks: [TranscriptMarkdownBlock], workspace: URL?,
                               webImages: TranscriptWebImages?, allowsLocalFiles: Bool = true) -> [(name: String, url: URL)] {
        var found: [(name: String, url: URL)] = []
        func visit(_ blocks: [TranscriptMarkdownBlock]) {
            for block in blocks {
                switch block {
                case let .pictures(pictures):
                    for picture in pictures {
                        let url: URL
                        switch TranscriptPictureTarget(picture.source, workspace: workspace) {
                        case let .image(image) where allowsLocalFiles || !image.isFileURL: url = image
                        case let .web(web):
                            guard let loaded = webImages?.loaded(web) else { continue }
                            url = loaded
                        default: continue
                        }
                        guard TranscriptImageThumbnails.shared.cachedPreview(for: url, size: .inline).map(\.isImage) ?? true
                        else { continue }
                        found.append((picture.label, url))
                    }
                case let .blockQuote(inner), let .details(_, _, inner): visit(inner)
                case let .unorderedList(items, _), let .orderedList(_, items, _): items.forEach { visit($0.blocks) }
                default: break
                }
            }
        }
        visit(blocks)
        return found
    }
}

extension TranscriptImageThumbnails.Preview {
    var isImage: Bool {
        if case .image = self { return true }
        return false
    }
}

private struct RemoteMarkdownPicture: View {
    let picture: TranscriptMarkdownPicture
    let source: URL
    let isOneOfSeveral: Bool
    let load: @MainActor (URL) async -> URL?
    @Environment(\.openImageViewer) private var openImageViewer
    @State private var copy: URL?
    @State private var isLoading = false
    @State private var failed = false

    var body: some View {
        Group {
            if let copy {
                TranscriptMarkdownPictureView(picture: picture, target: .image(copy), isOneOfSeveral: isOneOfSeveral) { url in
                    openImageViewer(ImageViewerRequest(items: [ImageViewerItem(name: picture.label, source: .url(url))], index: 0))
                }
            } else {
                HStack(spacing: 8) {
                    TranscriptPictureLink(name: picture.label, systemImage: "photo", help: picture.source, action: nil)
                    if isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(L10n.string(failed ? "Try again" : "Load image")) { isLoading = true }
                            .parityLinkButton()
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .task(id: isLoading) {
                    guard isLoading else { return }
                    copy = await load(source)
                    failed = copy == nil
                    isLoading = false
                }
            }
        }
        .layoutValue(key: TranscriptPictureRows.Scales.self, value: copy != nil)
    }
}

private struct TranscriptMarkdownPictureView: View {
    let picture: TranscriptMarkdownPicture
    let target: TranscriptPictureTarget
    let isOneOfSeveral: Bool
    let open: (URL) -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.transcriptWorkspaceURL) private var workspaceURL

    private var link: URL? {
        guard let written = picture.link else { return nil }
        let content = TranscriptInlineContent(markup: Document(parsing: "[link](<\(written)>)"))
        return content.resolved(relativeTo: workspaceURL).runs.compactMap(\.link).first
    }

    var body: some View {
        switch target {
        case let .image(url):
            TranscriptPictureImage(url: url, name: picture.label, link: link, isOneOfSeveral: isOneOfSeveral) { open(url) }
        case let .movie(url):
            TranscriptPictureMovie(url: url, name: picture.label, isOneOfSeveral: isOneOfSeveral)
        case let .audio(url):
            TranscriptPictureSound(url: url, name: picture.label)
        case let .file(url):
            TranscriptPictureLink(name: picture.label, systemImage: "doc", help: url.path(percentEncoded: false)) {
                openURL(url)
            }
        case let .web(url):
            TranscriptPictureWeb(url: url, name: picture.label, link: link, isOneOfSeveral: isOneOfSeveral, open: open)
        case .none:
            TranscriptPictureLink(name: picture.label, systemImage: "photo", help: picture.source, action: nil)
        }
    }

}

private struct TranscriptPictureWeb: View {
    let url: URL
    let name: String
    let link: URL?
    let isOneOfSeveral: Bool
    let open: (URL) -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.transcriptWebImages) private var webImages
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let destination = link ?? url
        let phase = webImages?.phase(url)
        if case let .loaded(memory)? = phase {
            TranscriptPictureImage(url: memory, name: name, link: destination, isOneOfSeveral: isOneOfSeveral) { open(memory) }
        } else {
            HStack(spacing: 8 * interfaceScale) {
                TranscriptPictureLink(name: name, systemImage: "globe", detail: destination.host(),
                                      help: url.absoluteString) {
                    openURL(destination)
                }
                if let webImages, url.scheme?.lowercased() == "https" {
                    switch phase {
                    case .loading?:
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel(L10n.string("Loading"))
                    case .failed?:
                        Text(L10n.string("Couldn't load the image."))
                            .font(.system(size: 12 * interfaceScale))
                            .foregroundStyle(.secondary)
                        Button(L10n.string("Try again")) { webImages.load(url) }
                            .parityLinkButton()
                            .font(.system(size: 12 * interfaceScale))
                    default:
                        Button(L10n.string("Load image")) { webImages.load(url) }
                            .parityLinkButton()
                            .font(.system(size: 12 * interfaceScale))
                            .help(L10n.format("Loads it from %@, without cookies.", url.host() ?? url.absoluteString))
                    }
                }
            }
        }
    }
}

private struct TranscriptPictureImage: View {
    let url: URL
    let name: String
    let link: URL?
    let isOneOfSeveral: Bool
    let open: () -> Void

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @State private var read: (url: URL, size: CGSize?)?

    var body: some View {
        let maxHeight = (isOneOfSeveral ? TranscriptMarkdownPictures.maximumHeightOfSeveral
                                        : TranscriptMarkdownPictures.maximumHeight) * interfaceScale
        Group {
            switch size {
            case let size??:
                Button(action: open) {
                    ConversationToolImageFrame(pixelSize: size, maxHeight: maxHeight) {
                        TranscriptPictureBitmap(url: url, size: isOneOfSeveral ? .detail : .inline)
                    }
                    .background(ParityTheme.subtleFill)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(ParityTheme.separator) }
                    .contentShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityLabel(name)
                .help(L10n.string("View the image"))
                .contextMenu { menu }
            case .some(nil):
                TranscriptPictureLink(name: name, systemImage: "photo", help: url.isFileURL ? url.path(percentEncoded: false) : name,
                                      action: nil)
            case nil:
                RoundedRectangle(cornerRadius: 8)
                    .fill(ParityTheme.subtleFill)
                    .frame(width: min(maxHeight * 1.6, 360 * interfaceScale), height: maxHeight / 2)
                    .accessibilityLabel(name)
            }
        }
        .task(id: url) {
            guard size == nil else { return }
            let size = await TranscriptImageThumbnails.shared.pointSize(for: url)
            guard !Task.isCancelled else { return }
            read = (url, size)
        }
    }

    private var size: CGSize?? {
        if let read, read.url == url { return read.size }
        return TranscriptImageThumbnails.shared.cachedPointSize(for: url).map { .some($0) }
    }

    @Environment(\.openURL) private var openURL

    @ViewBuilder
    private var menu: some View {
        if let link {
            Button(L10n.string("Open Link")) { openURL(link) }
            Divider()
        }
        ImageContextMenu(ImageViewerItem(name: name, source: .url(url)), view: open)
    }
}

private struct TranscriptPictureBitmap: NSViewRepresentable {
    let url: URL
    let size: TranscriptImageThumbnails.Size

    func makeNSView(context: Context) -> TranscriptPictureBitmapView {
        let view = TranscriptPictureBitmapView()
        view.show(url, size: size)
        return view
    }

    func updateNSView(_ view: TranscriptPictureBitmapView, context: Context) {
        view.show(url, size: size)
    }

    static func dismantleNSView(_ view: TranscriptPictureBitmapView, coordinator: ()) {
        view.release()
    }
}

final class TranscriptPictureBitmapView: ConversationOnScreenView {
    private var url: URL?
    private var size: TranscriptImageThumbnails.Size = .inline
    private var loading: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspectFill
        onScreenChanged = { [weak self] isOnScreen in self?.update(isOnScreen: isOnScreen) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var wantsUpdateLayer: Bool { true }

    var isDrawn: Bool { layer?.contents != nil }

    func show(_ url: URL, size: TranscriptImageThumbnails.Size) {
        guard url != self.url || size != self.size else { return }
        self.url = url
        self.size = size
        release()
        update(isOnScreen: isOnScreen)
    }

    func release() {
        loading?.cancel()
        loading = nil
        layer?.contents = nil
    }

    private func update(isOnScreen: Bool) {
        guard isOnScreen else {
            release()
            return
        }
        guard let url, layer?.contents == nil, loading == nil else { return }
        if case let .image(image)? = TranscriptImageThumbnails.shared.cachedPreview(for: url, size: size) {
            layer?.contents = image
            return
        }
        let size = size
        loading = Task { [weak self] in
            let preview = await TranscriptImageThumbnails.shared.preview(for: url, size: size)
            guard let self, !Task.isCancelled, self.url == url else { return }
            self.loading = nil
            if self.isOnScreen, case let .image(image) = preview { self.layer?.contents = image }
        }
    }
}

private struct TranscriptPictureLink: View {
    let name: String
    let systemImage: String
    var detail: String? = nil
    let help: String
    let action: (() -> Void)?

    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        if let action {
            Button(action: action) { label }
                .buttonStyle(.plain)
                .parityPointer()
                .help(help)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isLink)
        } else {
            label
                .help(help)
                .accessibilityElement(children: .combine)
        }
    }

    private var label: some View {
        HStack(spacing: 6 * interfaceScale) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(action == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(ParityTheme.accentText))
            if let detail {
                Text(detail)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13 * interfaceScale))
        .padding(.horizontal, 8 * interfaceScale)
        .frame(height: 28 * interfaceScale)
        .frame(maxWidth: 360 * interfaceScale, alignment: .leading)
        .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct TranscriptPictureRows: Layout {
    struct Scales: LayoutValueKey {
        static let defaultValue = false
    }

    var spacing: CGFloat
    var maximumHeight: CGFloat
    var minimumHeight: CGFloat

    private struct Item {
        let natural: CGSize
        let scales: Bool
        var aspect: CGFloat { natural.width / max(natural.height, 1) }
    }

    private struct Row {
        var items: [Int] = []
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let placed = place(subviews, width: width)
        let used = placed.map { $0.frame.maxX }.max() ?? 0
        let height = placed.map { $0.frame.maxY }.max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, placement) in place(subviews, width: bounds.width).enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + placement.frame.minX, y: bounds.minY + placement.frame.minY),
                                  proposal: ProposedViewSize(placement.frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> [(frame: CGRect, index: Int)] {
        let items = subviews.map { subview in
            Item(natural: subview.sizeThatFits(.unspecified), scales: subview[Scales.self])
        }
        var rows: [Row] = []
        var row = Row()
        for index in items.indices {
            let candidate = row.items + [index]
            if row.items.isEmpty || height(of: candidate, items: items, width: width) >= minimumHeight {
                row.items = candidate
            } else {
                rows.append(row)
                row = Row(items: [index])
            }
        }
        if !row.items.isEmpty { rows.append(row) }
        var frames: [(frame: CGRect, index: Int)] = []
        var y: CGFloat = 0
        for row in rows {
            let shared = height(of: row.items, items: items, width: width)
            var x: CGFloat = 0
            var rowHeight: CGFloat = 0
            for index in row.items {
                let item = items[index]
                let size: CGSize
                if item.scales {
                    let height = min(shared, item.natural.height)
                    size = CGSize(width: (height * item.aspect).rounded(), height: height.rounded())
                } else {
                    size = CGSize(width: min(item.natural.width, width), height: item.natural.height)
                }
                frames.append((CGRect(origin: CGPoint(x: x, y: y), size: size), index))
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            y += rowHeight + spacing
        }
        return frames.sorted { $0.index < $1.index }
    }

    private func height(of row: [Int], items: [Item], width: CGFloat) -> CGFloat {
        let fixed = row.filter { !items[$0].scales }.reduce(0) { $0 + items[$1].natural.width }
        let aspects = row.filter { items[$0].scales }.reduce(0) { $0 + items[$1].aspect }
        let gaps = spacing * CGFloat(max(row.count - 1, 0))
        guard fixed + gaps <= width else { return 0 }
        guard aspects > 0 else { return maximumHeight }
        return min(maximumHeight, max(0, width - fixed - gaps) / aspects)
    }
}

@MainActor
final class TranscriptMediaPlayback {
    static let shared = TranscriptMediaPlayback()
    private weak var playing: AVPlayer?

    func start(_ player: AVPlayer) {
        if let playing, playing !== player { playing.pause() }
        playing = player
        player.play()
    }
}

private struct TranscriptPictureMovie: View {
    let url: URL
    let name: String
    let isOneOfSeveral: Bool

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @State private var read: (url: URL, size: CGSize?)?
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        let maxHeight = (isOneOfSeveral ? TranscriptMarkdownPictures.maximumHeightOfSeveral
                                        : TranscriptMarkdownPictures.maximumHeight) * interfaceScale
        Group {
            switch size {
            case let size?? where !failed:
                ConversationToolImageFrame(pixelSize: size, maxHeight: maxHeight) {
                    if let player {
                        NativeFilePlayer(player: player, audioOnly: false, allowsFullScreen: true, onFailure: { failed = true })
                    } else {
                        Button(action: play) {
                            TranscriptPictureBitmap(url: url, size: isOneOfSeveral ? .detail : .inline)
                                .overlay { playBadge }
                        }
                        .buttonStyle(.plain)
                        .parityPointer()
                        .accessibilityLabel(name)
                        .help(L10n.string("Play"))
                    }
                }
                .background(Color.black.opacity(0.85))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(ParityTheme.separator) }
                .contextMenu {
                    Button(L10n.string("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            case nil where !failed:
                RoundedRectangle(cornerRadius: 8)
                    .fill(ParityTheme.subtleFill)
                    .frame(width: min(maxHeight * 1.6, 360 * interfaceScale), height: maxHeight / 2)
                    .accessibilityLabel(name)
            default:
                TranscriptPictureFileLink(url: url, name: name, systemImage: "play.rectangle")
            }
        }
        .task(id: url) {
            guard size == nil else { return }
            let size = await TranscriptImageThumbnails.shared.pointSize(for: url)
            guard !Task.isCancelled else { return }
            read = (url, size)
        }
    }

    private var size: CGSize?? {
        if let read, read.url == url { return read.size }
        return TranscriptImageThumbnails.shared.cachedPointSize(for: url).map { .some($0) }
    }

    private var playBadge: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: "play.fill")
                .font(.system(size: 20 * interfaceScale, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 52 * interfaceScale, height: 52 * interfaceScale)
                .background(.black.opacity(0.55), in: Circle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let duration = TranscriptImageThumbnails.shared.cachedDuration(of: url) {
                Text(TranscriptMediaDuration.text(duration))
                    .font(.system(size: 11 * interfaceScale, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6 * interfaceScale)
                    .padding(.vertical, 2 * interfaceScale)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(8 * interfaceScale)
            }
        }
    }

    private func play() {
        let player = AVPlayer(url: url)
        self.player = player
        TranscriptMediaPlayback.shared.start(player)
    }
}

private struct TranscriptPictureSound: View {
    let url: URL
    let name: String

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @State private var duration: Double?
    @State private var player: AVPlayer?
    @State private var failed = false

    var body: some View {
        if failed {
            TranscriptPictureFileLink(url: url, name: name, systemImage: "waveform")
        } else if let player {
            NativeFilePlayer(player: player, audioOnly: true, onFailure: { failed = true })
                .frame(width: 360 * interfaceScale, height: 44 * interfaceScale)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            Button(action: play) {
                HStack(spacing: 8 * interfaceScale) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11 * interfaceScale, weight: .semibold))
                        .frame(width: 24 * interfaceScale, height: 24 * interfaceScale)
                        .background(ParityTheme.selectedFill, in: Circle())
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let duration {
                        Text(TranscriptMediaDuration.text(duration))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 13 * interfaceScale))
                .padding(.horizontal, 8 * interfaceScale)
                .frame(height: 36 * interfaceScale)
                .frame(maxWidth: 360 * interfaceScale, alignment: .leading)
                .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .parityPointer()
            .help(L10n.string("Play"))
            .accessibilityLabel(name)
            .task(id: url) {
                let seconds = await TranscriptImageThumbnails.shared.duration(of: url)
                guard !Task.isCancelled else { return }
                duration = seconds
            }
        }
    }

    private func play() {
        let player = AVPlayer(url: url)
        self.player = player
        TranscriptMediaPlayback.shared.start(player)
    }
}

private struct TranscriptPictureFileLink: View {
    let url: URL
    let name: String
    let systemImage: String

    @Environment(\.openURL) private var openURL

    var body: some View {
        TranscriptPictureLink(name: name, systemImage: systemImage, help: url.path(percentEncoded: false)) { openURL(url) }
    }
}

enum TranscriptMediaDuration {
    static func text(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3_600, minutes = total / 60 % 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}
