import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class AnswerMediaReading {
    struct Film {
        let size: ImagePixelSize
        let seconds: Double?
        let still: BitmapImage?
    }

    enum State {
        case reading
        case film(Film)
        case sound(Double?)
        case failed
    }

    let url: URL
    private(set) var state: State { didSet { onChange?() } }
    var onChange: (@MainActor () -> Void)?

    init(film url: URL) {
        self.url = url
        state = .reading
        Task { state = await Self.film(url).map { .film($0) } ?? .failed }
    }

    init(sound url: URL) {
        self.url = url
        state = .sound(nil)
        Task {
            guard let file = await Self.file(url) else { return state = .failed }
            let facts = try? await file.properties?.getMusicPropertiesAsync()?.get()
            if let seconds = Self.seconds(facts?.duration) { state = .sound(seconds) }
        }
    }

    static func file(_ url: URL) async -> StorageFile? {
        try? await StorageFile.getFileFromPathAsync(url.nativePath)?.get()
    }

    static func source(of file: StorageFile) async -> MediaSource? {
        guard let source = try? MediaSource.createFromStorageFile(file),
              (try? await source.openAsync()?.get()) != nil else { return nil }
        return source
    }

    static func size(of file: StorageFile) async -> ImagePixelSize? {
        (try? await file.properties?.getVideoPropertiesAsync()?.get()).flatMap { size(of: $0) }
    }

    private static func size(of facts: VideoProperties) -> ImagePixelSize? {
        guard facts.width > 0, facts.height > 0 else { return nil }
        let isOnItsSide = facts.orientation == .rotate90 || facts.orientation == .rotate270
        let (width, height) = isOnItsSide ? (facts.height, facts.width) : (facts.width, facts.height)
        return ImagePixelSize(width: Int(width), height: Int(height))
    }

    private static func film(_ url: URL) async -> Film? {
        guard let file = await file(url), let facts = try? await file.properties?.getVideoPropertiesAsync()?.get(),
              let size = size(of: facts) else { return nil }
        return Film(size: size, seconds: seconds(facts.duration), still: await still(of: file))
    }

    private static func still(of file: StorageFile) async -> BitmapImage? {
        guard let thumbnail = try? await file.getThumbnailAsync(.singleItem, 1_024, .resizeThumbnail)?.get(),
              thumbnail.type == .image else { return nil }
        let bitmap = BitmapImage()
        guard (try? await bitmap.setSourceAsync(thumbnail)?.get()) != nil else { return nil }
        return bitmap
    }

    private static func seconds(_ length: TimeSpan?) -> Double? {
        guard let length, length.duration > 0 else { return nil }
        return Double(length.duration) / 10_000_000
    }
}

@MainActor
final class AnswerMediaPlayer {
    static let soundHeight = 48.0
    static let soundWidth = 360.0
    private static let controlsInset = 12.0
    private static weak var playing: AnswerMediaPlayer?

    let element = MediaPlayerElement()
    private let ended: @MainActor (_ hasFailed: Bool) -> Void
    private var isOver = false

    init(_ url: URL, name: String, isSound: Bool, ended: @escaping @MainActor (_ hasFailed: Bool) -> Void) {
        self.ended = ended
        let controls = MediaTransportControls()
        controls.isCompact = true
        controls.showAndHideAutomatically = !isSound
        element.transportControls = controls
        element.areTransportControlsEnabled = true
        element.autoPlay = true
        if isSound {
            element.margin = Thickness(left: -Self.controlsInset, top: -Self.controlsInset,
                                       right: -Self.controlsInset, bottom: -Self.controlsInset)
        }
        try? AutomationProperties.setName(element, name)
        element.unloaded.addHandler { [weak self] sender, _ in
            guard let player = sender as? MediaPlayerElement, !player.isLoaded else { return }
            player.source = nil
            self?.end(hasFailed: false)
        }
        Task { await start(url) }
    }

    private func start(_ url: URL) async {
        guard let file = await AnswerMediaReading.file(url), let source = await AnswerMediaReading.source(of: file) else {
            return end(hasFailed: true)
        }
        guard !isOver else { return }
        if let playing = Self.playing { try? playing.element.mediaPlayer?.pause() }
        Self.playing = self
        element.source = source
        if let opened = element.mediaPlayer {
            opened.mediaFailed.addHandler { @Sendable [weak self] _, _ in
                let player = self
                Task { @MainActor in player?.end(hasFailed: true) }
            }
        }
        QAEventLog.shared.write("answer media: playing \(QAEventLog.masked(url.lastPathComponent))")
    }

    private func end(hasFailed: Bool) {
        guard !isOver else { return }
        isOver = true
        element.source = nil
        ended(hasFailed)
    }
}

@MainActor
enum AnswerMedia {
    static let playGlyph = "\u{E768}"
    private static let backdrop = ThemeColor(light: .ink(0.85), dark: .ink(0.85))
    private static let badge = ThemeColor(light: .ink(0.55), dark: .ink(0.55))
    private static let onBadge = ThemeColor(light: .gray(1), dark: .gray(1))

    static func film(_ film: AnswerMediaReading.Film, name: String, file: URL, play: @escaping @MainActor () -> Void) -> Button {
        let stage = Grid()
        stage.background = backdrop.brush
        stage.cornerRadius = ConversationStyle.corners(8)
        stage.borderBrush = WindowsTheme.separator.brush
        stage.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        if let still = film.still {
            let image = Image()
            image.source = still
            image.stretch = .uniformToFill
            stage.children.append(image)
        }
        let mark = ConversationStyle.icon(playGlyph, size: 20)
        mark.foreground = onBadge.brush
        let circle = card(mark, corner: 26)
        circle.width = 52
        circle.height = 52
        circle.horizontalAlignment = .center
        circle.verticalAlignment = .center
        stage.children.append(circle)
        if let seconds = film.seconds {
            let words = ConversationStyle.text(TranscriptMediaDuration.text(seconds), size: 11, selectable: false, wraps: false)
            words.foreground = onBadge.brush
            ConversationStyle.steadyDigits(words)
            let length = card(words, corner: 9)
            length.padding = Thickness(left: 6, top: 2, right: 6, bottom: 2)
            length.margin = Thickness(left: 0, top: 0, right: 8, bottom: 8)
            length.horizontalAlignment = .right
            length.verticalAlignment = .bottom
            stage.children.append(length)
        }
        let button = button(stage, name: name, play: play)
        button.horizontalAlignment = .stretch
        button.verticalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.verticalContentAlignment = .stretch
        let menu = DesignMenus.menu(of: .conversation)
        menu.items.append(TaskActions.item(L10n.string("Show in File Explorer")) { WindowsFileExplorer.reveal(file) })
        button.contextFlyout = menu
        return button
    }

    static func sound(_ name: String, seconds: Double?, play: @escaping @MainActor () -> Void) -> Button {
        let circle = Border()
        circle.width = 24
        circle.height = 24
        circle.cornerRadius = ConversationStyle.corners(12)
        circle.background = WindowsTheme.selectedFill.brush
        circle.child = ConversationStyle.icon(playGlyph, size: 11)
        let words = MiddleLabel(name, color: WindowsTheme.text, weight: 400).view
        words.maxWidth = seconds == nil ? 310 : 250
        var pieces: [UIElement] = [circle, words]
        if let seconds {
            pieces.append(ConversationStyle.steady(ConversationStyle.text(
                TranscriptMediaDuration.text(seconds), size: 13, tone: .secondary, selectable: false, wraps: false)))
        }
        for piece in pieces { (piece as? FrameworkElement)?.verticalAlignment = .center }
        let frame = Border()
        frame.minHeight = 36
        frame.padding = Thickness(left: 8, top: 0, right: 12, bottom: 0)
        frame.background = WindowsTheme.subtleFill.brush
        frame.cornerRadius = ConversationStyle.corners(8)
        frame.child = ConversationStyle.row(pieces, shortening: 1, spacing: 8)
        return button(frame, name: name, play: play)
    }

    private static func card(_ content: UIElement, corner: Double) -> Border {
        let card = Border()
        card.background = badge.brush
        card.cornerRadius = ConversationStyle.corners(corner)
        card.child = content
        return card
    }

    private static func button(_ content: UIElement, name: String, play: @escaping @MainActor () -> Void) -> Button {
        let button = ConversationStyle.plainButton(content, name: name, action: play)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.cornerRadius = ConversationStyle.corners(8)
        HoverHint.show(L10n.string("Play"), on: button)
        return button
    }
}
