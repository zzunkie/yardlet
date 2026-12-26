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
        if old?.picture != look.picture {
            picture.children.clear()
            if let data = look.picture {
                let image = PackagedImage.element(data, size: size)
                image.stretch = .uniformToFill
                picture.children.append(image)
            }
        }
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
