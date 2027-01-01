import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class AnswerPictureReading {
    enum State {
        case reading(ImagePixelSize?)
        case shown(BitmapImage, ImagePixelSize)
        case failed
    }

    private(set) var state = State.reading(nil) {
        didSet {
            let told = followers
            if case .reading = state {} else { followers = [] }
            told.forEach { $0() }
        }
    }
    private var followers: [@MainActor () -> Void] = []

    private struct Kept { weak var reading: AnswerPictureReading? }
    private static var kept: [String: Kept] = [:]

    static func of(_ url: URL, in workspace: URL? = nil, isLarge: Bool = false) -> AnswerPictureReading {
        let key = key(for: url, in: workspace) + (isLarge ? " large" : "")
        if let known = kept[key]?.reading { return known }
        kept = kept.filter { $0.value.reading != nil }
        let reading = AnswerPictureReading()
        kept[key] = Kept(reading: reading)
        let (width, height) = isLarge ? (3_840, 2_160) : (1_920, 960)
        reading.read(url, limit: ImagePixelSize(width: width, height: height),
                     moves: isLarge && UWP.UISettings().animationsEnabled)
        return reading
    }

    private static func key(for url: URL, in workspace: URL?) -> String {
        let path = PathRules.current.path(of: url)
        guard url.isFileURL, WorkspaceFileLocation.canLookQuickly(at: path, from: workspace),
              let file = try? FileManager.default.attributesOfItem(atPath: path) else { return url.absoluteString }
        let changed = (file[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        return "\(url.absoluteString) \(changed) \(file[.size] ?? 0)"
    }

    static func hasFailed(_ url: URL, in workspace: URL?) -> Bool {
        if case .failed? = kept[key(for: url, in: workspace)]?.reading?.state { true } else { false }
    }

    func follow(_ change: @escaping @MainActor () -> Void) { followers.append(change) }

    private func read(_ url: URL, limit: ImagePixelSize, moves: Bool) {
        Task {
            let picture = ConversationPicture(key: url.absoluteString, name: "", source: .url(url))
            var data = picture.inlineData
            var size = if let data { ImagePixelSize(head: data) } else { await Self.size(ofFile: url) }
            var natural = size
            if size == nil, let drawing = await DrawingPictures.picture(of: picture) {
                (data, size, natural) = (drawing.png, ImagePixelSize(head: drawing.png), drawing.pixels)
            }
            if let natural { state = .reading(natural) }
            let bitmap = BitmapImage()
            bitmap.autoPlay = moves
            if let size {
                let fitted = size.fitting(width: limit.width, height: limit.height)
                if fitted != size { bitmap.decodePixelWidth = Int32(fitted.width) }
            }
            let isRead = if let data { await PackagedImage.read(data, into: bitmap) } else {
                await PackagedImage.read(url, into: bitmap)
            }
            let shown = natural ?? ImagePixelSize(width: Int(bitmap.pixelWidth), height: Int(bitmap.pixelHeight))
            state = isRead && shown.width > 0 && shown.height > 0 ? .shown(bitmap, shown) : .failed
        }
    }

    @concurrent nonisolated static func size(ofFile url: URL) async -> ImagePixelSize? {
        guard let file = try? FileHandle.reading(url) else { return nil }
        defer { try? file.close() }
        return (try? file.read(upToCount: ImagePixelSize.headLength)).flatMap { ImagePixelSize(head: $0) }
    }
}

@MainActor
final class AnswerPictures {
    private static let pixelRounding: CGFloat = 2

    private struct Place {
        let picture: TranscriptMarkdownPicture
        let target: TranscriptPictureTarget
        let holder = Border()
        var image: URL?
        var reading: AnswerPictureReading?
        var media: AnswerMediaReading?
        var player: AnswerMediaPlayer?
        var hasFailed = false
        var isOnItsWay = false
        var item = TranscriptPicturePlacement.Item(natural: .zero, scales: false)
    }

    private var places: [Place]
    private let message: @MainActor () -> [TranscriptMarkdownPicture]
    private let links: ConversationLinks
    private let placement: TranscriptPicturePlacement
    private var width: CGFloat = 0

    static func view(_ pictures: [TranscriptMarkdownPicture], of message: @escaping @MainActor () -> [TranscriptMarkdownPicture],
                     links: ConversationLinks) -> UIElement {
        let rows = AnswerPictures(pictures, of: message, links: links)
        let view = Grid()
        for place in rows.places { view.children.append(place.holder) }
        view.sizeChanged.addHandler { _, change in
            guard let change else { return }
            rows.fit(CGFloat(change.newSize.width))
        }
        return view
    }

    private init(_ pictures: [TranscriptMarkdownPicture], of message: @escaping @MainActor () -> [TranscriptMarkdownPicture],
                 links: ConversationLinks) {
        self.message = message
        self.links = links
        let highest = TranscriptPicturePlacement.maximumHeight(isOneOfSeveral: pictures.count > 1)
        placement = TranscriptPicturePlacement(maximumHeight: highest)
        places = pictures.map { picture in
            let target = Self.shown(picture.source, links: links)
            return Place(picture: picture, target: target)
        }
        for index in places.indices {
            places[index].holder.horizontalAlignment = .left
            places[index].holder.verticalAlignment = .top
            switch places[index].target {
            case let .image(url): read(url, at: index)
            case let .web(url): follow(url, at: index)
            case let .movie(url): read(AnswerMediaReading(film: url), at: index)
            case let .audio(url): read(AnswerMediaReading(sound: url), at: index)
            case let .file(url): readFromHost(url, at: index)
            case .none: break
            }
            fill(index)
        }
    }

    private func read(_ url: URL, at index: Int) {
        places[index].image = url
        places[index].reading = .of(url, in: links.workspace)
        places[index].reading?.follow { [weak self] in self?.refill(index) }
    }

    private func readFromHost(_ link: URL, at index: Int) {
        guard let pictures = links.hostPictures, HostPictures.isPicture(link) else { return }
        places[index].isOnItsWay = true
        Task { [weak self] in
            let copy = await pictures.copy(of: link)
            guard let self else { return }
            self.places[index].isOnItsWay = false
            if let copy { self.read(copy, at: index) }
            self.refill(index)
        }
    }

    private func read(_ media: AnswerMediaReading, at index: Int) {
        places[index].media = media
        media.onChange = { [weak self] in
            guard let self, self.places[index].player == nil else { return }
            self.refill(index)
        }
    }

    private func play(_ index: Int) {
        guard let media = places[index].media, places[index].player == nil else { return }
        let isSound = if case .sound = media.state { true } else { false }
        let name = places[index].picture.label
        places[index].player = AnswerMediaPlayer(media.url, name: name, isSound: isSound) { [weak self] hasFailed in
            guard let self else { return }
            self.places[index].player = nil
            self.places[index].hasFailed = hasFailed
            self.fill(index)
            self.arrange()
        }
        fill(index)
        arrange()
    }

    private func follow(_ url: URL, at index: Int) {
        guard let web = links.webImages, places[index].image == nil else { return }
        if let loaded = web.loaded(url) { return read(loaded, at: index) }
        withObservationTracking { _ = web.phase(url) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.follow(url, at: index)
                self.refill(index)
            }
        }
    }

    static func shown(_ source: String, links: ConversationLinks) -> TranscriptPictureTarget {
        let target = TranscriptPictureTarget(source, workspace: links.workspace)
        guard links.filesAreOnHost else { return target.isLocalFile && links.openFile == nil ? .none : target }
        guard target == .none || target.isLocalFile else { return target }
        let file = TranscriptPictureTarget.linkURL(source).flatMap(RemoteFileReference.file).flatMap(links.placed)
        return file.flatMap(links.target).map { .file($0) } ?? .none
    }

    private func refill(_ index: Int) {
        links.pages.change(places[index].holder) {
            fill(index)
            arrange()
        }
    }

    private func fit(_ width: CGFloat) {
        guard width > 0, width != self.width else { return }
        self.width = width
        arrange()
    }

    private func arrange() {
        guard width > 0 else { return }
        for (place, frame) in zip(places, placement.frames(places.map(\.item), width: width)) {
            place.holder.margin = Thickness(left: Double(frame.minX), top: Double(frame.minY), right: 0, bottom: 0)
            place.holder.width = Double(frame.width)
            place.holder.height = Double(frame.height)
        }
    }

    private func fill(_ index: Int) {
        let place = places[index]
        if let media = place.media, !place.hasFailed { return fill(index, with: media) }
        switch place.reading?.state {
        case let .shown(bitmap, size)?:
            places[index].item = .init(natural: CGSize(width: size.width, height: size.height), scales: true)
            place.holder.child = drawn(bitmap, place)
        case let .reading(size)?:
            keepRoom(index, size)
        case nil where place.isOnItsWay:
            keepRoom(index, nil)
        case .failed?, nil:
            self.place(chip(place), at: index, height: 28)
        }
    }

    private func fill(_ index: Int, with media: AnswerMediaReading) {
        let place = places[index], name = place.picture.label
        let play: @MainActor () -> Void = { [weak self] in self?.play(index) }
        switch media.state {
        case .reading: keepRoom(index, nil)
        case let .film(film):
            places[index].item = .init(natural: CGSize(width: film.size.width, height: film.size.height), scales: true)
            place.holder.child = place.player?.element ?? AnswerMedia.film(film, name: name, file: media.url, play: play)
        case let .sound(seconds):
            guard let player = place.player else {
                return self.place(AnswerMedia.sound(name, seconds: seconds, play: play), at: index, height: 36)
            }
            let natural = CGSize(width: AnswerMediaPlayer.soundWidth, height: AnswerMediaPlayer.soundHeight)
            places[index].item = .init(natural: natural, scales: false)
            place.holder.child = player.element
        case .failed: self.place(chip(place), at: index, height: 28)
        }
    }

    private func keepRoom(_ index: Int, _ size: ImagePixelSize?) {
        let natural = size.map { CGSize(width: $0.width, height: $0.height) }
            ?? CGSize(width: min(placement.maximumHeight * 1.6, 360), height: placement.maximumHeight / 2)
        places[index].item = .init(natural: natural, scales: true)
        let room = Border()
        room.background = WindowsTheme.subtleFill.brush
        room.cornerRadius = ConversationStyle.corners(8)
        try? AutomationProperties.setName(room, places[index].picture.label)
        places[index].holder.child = room
    }

    private func place(_ element: FrameworkElement, at index: Int, height: CGFloat) {
        try? element.measure(.init(width: .infinity, height: .infinity))
        let natural = CGSize(width: CGFloat(element.desiredSize.width).rounded(.up) + Self.pixelRounding,
                             height: CGFloat(TextScale.shared.value.height(Double(height), holding: ConversationStyle.bodySize)))
        places[index].item = .init(natural: natural, scales: false)
        places[index].holder.child = element
    }

    private func drawn(_ bitmap: BitmapImage, _ place: Place) -> UIElement {
        guard let url = place.image else { return chip(place) }
        let picture = ConversationPicture(key: url.absoluteString, name: place.picture.label, source: .url(url))
        return Self.button(bitmap, picture, link: destination(place), links: links, home: home(place)) { [weak self] root in
            self?.open(url, over: root)
        }
    }

    private func home(_ place: Place) -> FilePreviews.Home {
        guard links.filesAreOnHost, case let .file(link) = Self.shown(place.picture.source, links: links),
              let path = RemoteFileReference.location(link)?.relativePath else { return .thisPC }
        let folder = links.hostDocument?.workspace
        return .host(path: { RemoteFileReference.hostPath(path, in: folder) ?? path })
    }

    private func open(_ url: URL, over root: XamlRoot?) {
        var shown = pictures(in: message())
        if !shown.contains(where: { $0.url == url }) { shown = pictures(in: places.map(\.picture)) }
        guard let index = shown.firstIndex(where: { $0.url == url }) else { return }
        ImageViewer.open(shown.map(\.item), at: index, over: root)
    }

    private func pictures(in pictures: [TranscriptMarkdownPicture]) -> [(url: URL, item: ImageViewer.Item)] {
        pictures.compactMap { picture in
            let target = Self.shown(picture.source, links: links)
            let url: URL? = switch target {
            case let .image(url): url
            case let .web(url): links.webImages?.loaded(url)
            case let .file(link): links.hostPictures?.loaded(link)
            default: nil
            }
            guard let url, !AnswerPictureReading.hasFailed(url, in: links.workspace) else { return nil }
            var item = ImageViewer.Item(ConversationPicture(key: url.absoluteString, name: picture.label, source: .url(url)))
            if links.filesAreOnHost, case .file = target { item.file = nil }
            return (url, item)
        }
    }

    static func button(_ bitmap: BitmapImage, _ picture: ConversationPicture, link: URL? = nil,
                       links: ConversationLinks = ConversationLinks(), home: FilePreviews.Home = .thisPC,
                       open: @escaping @MainActor (XamlRoot?) -> Void) -> Button {
        let image = Image()
        image.source = bitmap
        image.stretch = .uniform
        let outline = Border()
        outline.borderBrush = WindowsTheme.separator.brush
        outline.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        outline.cornerRadius = ConversationStyle.corners(8)
        let frame = Grid()
        frame.background = WindowsTheme.subtleFill.brush
        frame.cornerRadius = ConversationStyle.corners(8)
        frame.children.append(image)
        frame.children.append(outline)
        let button = Button()
        button.content = frame
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.borderThickness = button.padding
        button.minWidth = 0
        button.minHeight = 0
        button.cornerRadius = ConversationStyle.corners(8)
        button.horizontalAlignment = .stretch
        button.verticalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.verticalContentAlignment = .stretch
        try? AutomationProperties.setName(button, picture.name)
        HoverHint.show(L10n.string("View the image"), on: button)
        button.click.addHandler { sender, _ in open((sender as? UIElement)?.xamlRoot) }
        button.contextFlyout = menu(for: picture, link: link, links: links, home: home, open: open)
        return button
    }

    private func destination(_ place: Place) -> URL? {
        let workspace = links.openFile == nil ? nil : links.workspace
        if let link = place.picture.target(in: workspace).flatMap(links.placed).flatMap(links.target) { return link }
        guard case let .web(url) = place.target else { return nil }
        return links.target(url)
    }

    private static func menu(for picture: ConversationPicture, link: URL?, links: ConversationLinks,
                             home: FilePreviews.Home, open: @escaping @MainActor (XamlRoot?) -> Void) -> MenuFlyout {
        let menu = DesignMenus.menu(of: .conversation)
        let root = ImageActions.root(of: menu)
        if let link {
            menu.items.append(TaskActions.item(L10n.string("Open Link")) { links.open(link) })
            menu.items.append(MenuFlyoutSeparator())
        }
        menu.items.append(TaskActions.item(L10n.string("View the image")) { open(root()) })
        ImageActions.add(to: menu, name: picture.name, source: picture.file, root: root) { await picture.originalData() }
        guard let file = picture.file else { return menu }
        menu.items.append(MenuFlyoutSeparator())
        for (title, action) in FilePreviews.outside(file, home) { menu.items.append(TaskActions.item(title, action: action)) }
        return menu
    }

    private func chip(_ place: Place) -> FrameworkElement {
        let name = place.picture.label
        switch place.target {
        case let .image(url):
            let help = url.isFileURL ? ConversationLinkMenu.copiedPath(url) : name
            return Self.chip(name, glyph: ConversationStyle.Glyph.picture, help: help)
        case let .movie(url), let .audio(url), let .file(url):
            let links = links
            let help = links.help(url)
            let glyph = place.media == nil ? ComposerParts.Glyph.file : AnswerMedia.playGlyph
            return Self.chip(name, glyph: glyph, help: help) { links.open(url) }
        case let .web(url):
            let links = links
            guard let destination = destination(place) else { fallthrough }
            let chip = Self.chip(name, glyph: "\u{E774}", detail: destination.host(), help: url.absoluteString) {
                links.open(destination)
            }
            guard let web = links.webImages, url.scheme?.lowercased() == "https" else { return chip }
            let row = ConversationStyle.row([chip] + Self.loading(url, from: web), shortening: 0, spacing: 8)
            for piece in row.children { (piece as? FrameworkElement)?.verticalAlignment = .center }
            return row
        case .none:
            return Self.chip(name, glyph: ConversationStyle.Glyph.picture, help: place.picture.source)
        }
    }

    private static func loading(_ url: URL, from web: TranscriptWebImages) -> [UIElement] {
        switch web.phase(url) {
        case .loading?:
            let ring = ConversationStyle.spinner(size: 14)
            try? AutomationProperties.setName(ring, L10n.string("Loading"))
            return [ring]
        case .failed?:
            let words = ConversationStyle.text(L10n.string("Couldn't load the image."), size: ConversationStyle.captionSize,
                                               tone: .secondary, selectable: false, wraps: false)
            return [words, load(L10n.string("Try again"), url, from: web)]
        default:
            let button = load(L10n.string("Load image"), url, from: web)
            let help = L10n.format("Loads it from %@, without cookies.", url.host() ?? url.absoluteString)
            HoverHint.show(help, on: button)
            return [button]
        }
    }

    private static func load(_ title: String, _ url: URL, from web: TranscriptWebImages) -> Button {
        let words = ConversationStyle.text(title, size: ConversationStyle.captionSize, selectable: false, wraps: false)
        words.foreground = WindowsTheme.accentText.brush
        return ConversationStyle.plainButton(words, name: title) { web.load(url) }
    }

    private static func chip(_ name: String, glyph: String, detail: String? = nil, help: String,
                             action: (@MainActor () -> Void)? = nil) -> FrameworkElement {
        let words = ConversationStyle.text(name, tone: .secondary, selectable: false, wraps: false)
        words.maxWidth = detail == nil ? 310 : 200
        if action != nil { words.foreground = WindowsTheme.accentText.brush }
        var pieces: [UIElement] = [ConversationStyle.icon(glyph, size: 13), words]
        if let detail {
            let more = ConversationStyle.text(detail, tone: .secondary, selectable: false, wraps: false)
            more.maxWidth = 110
            pieces.append(more)
        }
        let row = ConversationStyle.row(pieces, shortening: 1)
        for piece in pieces { (piece as? FrameworkElement)?.verticalAlignment = .center }
        let frame = Border()
        frame.minHeight = 28
        frame.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        frame.background = WindowsTheme.subtleFill.brush
        frame.cornerRadius = ConversationStyle.corners(6)
        frame.child = row
        let title = [name, detail].compactMap { $0 }.joined(separator: ", ")
        guard let action else {
            try? AutomationProperties.setName(frame, title)
            HoverHint.show(help, on: frame)
            return frame
        }
        let button = ConversationStyle.plainButton(frame, name: title, action: action)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.cornerRadius = ConversationStyle.corners(6)
        HoverHint.show(help, on: button)
        return button
    }
}
