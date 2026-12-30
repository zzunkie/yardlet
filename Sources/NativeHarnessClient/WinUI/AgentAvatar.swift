import Foundation
import UWP
import WinUI

extension PersonalAgentsWindowState {
    func look(of identity: PersonalAgentIdentity) -> AgentAvatar.Look? {
        center.agents.first { $0.id == identity }.map { AgentAvatar.Look($0, in: center) }
    }
}

@MainActor
final class AgentAvatar {
    struct Look: Equatable {
        var name: String
        var picture: Data?
        var sheet: PersonalAgentSpriteSheet?

        @MainActor
        init(_ agent: PersonalAgent, in center: PersonalAgentCenter) {
            name = agent.name
            picture = center.avatar(for: agent)
            sheet = center.spriteSheet(for: agent)
        }

        init(name: String) { self.name = name }

        var version: String { "\(name)|\(picture?.count ?? -1)|\(sheet?.version ?? "")" }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.name == rhs.name && lhs.sheet === rhs.sheet && lhs.picture == rhs.picture
        }
    }

    @MainActor
    private final class Pet {
        let frames: [PersonalAgentSpriteLayout.Motion: [BitmapImage]]
        init(_ frames: [PersonalAgentSpriteLayout.Motion: [BitmapImage]]) { self.frames = frames }
    }

    private struct Reading {
        weak var sheet: PersonalAgentSpriteSheet?
        let pet: Task<Pet?, Never>
    }

    private static var pictures: [Data: BitmapImage] = [:]
    private static var decoding: [Data: Task<Void, Never>] = [:]
    private static var readings: [ObjectIdentifier: Reading] = [:]
    private static let settings = UWP.UISettings()

    let view = Grid()
    private let size: Double
    private let plays: Bool
    private let circle = Border()
    private let letter = TextBlock()
    private let picture = Grid()
    private let petImage = Image()
    private var look: Look?
    private var pet: Pet?
    private var motion = PersonalAgentSpriteLayout.Motion.idle
    private var playing: Task<Void, Never>?
    var isPaused = false {
        didSet { if isPaused != oldValue { play() } }
    }

    init(size: Double, plays: Bool = false) {
        self.size = size
        self.plays = plays
        view.width = size
        view.height = size
        letter.fontSize = size * 0.46
        letter.isTextScaleFactorEnabled = false
        letter.fontWeight = UWP.FontWeight(weight: 600)
        letter.foreground = WindowsTheme.secondaryText.brush
        letter.horizontalAlignment = .center
        letter.verticalAlignment = .center
        let face = Grid()
        face.children.append(letter)
        face.children.append(picture)
        circle.cornerRadius = ConversationStyle.corners(size / 2)
        circle.background = WindowsTheme.selectedFill.brush
        circle.child = face
        view.children.append(circle)
        petImage.visibility = .collapsed
        view.children.append(petImage)
        try? AutomationProperties.setAccessibilityView(view, .raw)
        guard plays else { return }
        view.loaded.addHandler { [weak self] _, _ in self?.play() }
        view.unloaded.addHandler { [weak self] _, _ in self?.play() }
    }

    func show(_ look: Look, motion: PersonalAgentSpriteLayout.Motion = .idle) {
        let moves = motion != self.motion
        self.motion = motion
        guard look != self.look else {
            if moves { play() }
            return
        }
        let old = self.look
        self.look = look
        letter.text = look.name.first.map { String($0).uppercased() } ?? "·"
        if old?.picture != look.picture { showPicture(look.picture) }
        guard old == nil || old?.sheet !== look.sheet else { return }
        pet = nil
        drawPet()
        guard let sheet = look.sheet else { return }
        Task {
            let pet = await Self.pet(of: sheet)
            guard self.look?.sheet === sheet else { return }
            self.pet = pet
            drawPet()
        }
    }

    private func showPicture(_ data: Data?) {
        if let data, let known = Self.pictures[data] { return draw(known) }
        draw(nil)
        guard let data else { return }
        Task {
            await Self.read(data)
            guard look?.picture == data, let read = Self.pictures[data] else { return }
            draw(read)
        }
    }

    private func draw(_ bitmap: BitmapImage?) {
        picture.children.clear()
        letter.visibility = bitmap == nil ? .visible : .collapsed
        guard let bitmap else { return }
        let image = Image()
        image.width = size
        image.height = size
        image.stretch = .uniformToFill
        image.source = bitmap
        picture.children.append(image)
    }

    static func forgetPictures() { pictures = [:] }

    private static func read(_ data: Data) async {
        if let known = decoding[data] { return await known.value }
        let task = Task {
            defer { decoding[data] = nil }
            guard let pixels = PersonalAgentPictureRules.avatarSize(data) else { return }
            let bitmap = BitmapImage()
            PackagedImage.decode(bitmap, pixels, toCover: 128, by: 128)
            guard await PackagedImage.read(data, into: bitmap) else { return }
            if pictures.count >= 24 { pictures = [:] }
            pictures[data] = bitmap
        }
        decoding[data] = task
        await task.value
    }

    private static func pet(of sheet: PersonalAgentSpriteSheet) async -> Pet? {
        if let known = readings[ObjectIdentifier(sheet)], known.sheet === sheet { return await known.pet.value }
        readings = readings.filter { $0.value.sheet != nil }
        let data = sheet.data
        let reading = Task { @MainActor () -> Pet? in
            guard let pictures = await WindowsPetFrames.read(data)?.pictures else { return nil }
            var frames: [PersonalAgentSpriteLayout.Motion: [BitmapImage]] = [:]
            for (motion, pngs) in pictures {
                for png in pngs {
                    let bitmap = BitmapImage()
                    bitmap.decodePixelHeight = 96
                    guard await PackagedImage.read(png, into: bitmap) else { return nil }
                    frames[motion, default: []].append(bitmap)
                }
            }
            return Pet(frames)
        }
        readings[ObjectIdentifier(sheet)] = Reading(sheet: sheet, pet: reading)
        return await reading.value
    }

    private func drawPet() {
        petImage.visibility = pet == nil ? .collapsed : .visible
        circle.visibility = pet == nil ? .visible : .collapsed
        petImage.source = pet?.frames[.idle]?.first
        play()
    }

    private func stop() {
        playing?.cancel()
        playing = nil
    }

    private func play() {
        stop()
        guard plays, !isPaused, view.isLoaded, let images = pet?.frames[motion], images.count > 1,
              Self.settings.animationsEnabled else {
            if let still = pet?.frames[.idle]?.first { petImage.source = still }
            return
        }
        let durations = motion.durations
        playing = Task { [weak self] in
            var step = 0
            while !Task.isCancelled, let image = self?.petImage {
                image.source = images[step]
                try? await Task.sleep(for: .seconds(durations[step]))
                step = (step + 1) % min(images.count, durations.count)
            }
        }
    }
}
