import Foundation

enum BotCreatureMood: String, CaseIterable, Sendable {
    case rest, work, ask, done, off
}

enum BotFaceAnimation: Equatable, Sendable {
    case still
    case pulse
    case continuous
}

struct BotCreaturePose: Equatable, Sendable {
    var lid = 1.0, x = 0.0, y = 0.0, lift = 0.0, squash = 0.0, wide = 1.0, tilt = 0.0, slide = 0.0, wing = 0.0
    var brow = 0.0, away = 0.0

    static let resting = BotCreaturePose()
    static let settledOff = BotCreaturePose(away: 1)

    var wholeBody: BotCreaturePose {
        BotCreaturePose(lift: lift, squash: squash, wide: wide, tilt: tilt, slide: slide, away: away)
    }
}

enum BotCreatureMotion {
    static let loop = 3.4
    static let halfTurn = acos(-1.0)
    static let framesPerSecond = 30.0

    static func ease(_ t: Double) -> Double {
        let c = min(1, max(0, t))
        return c * c * (3 - 2 * c)
    }

    static func pulseLength(_ mood: BotCreatureMood) -> Double? {
        switch mood {
        case .done: 1.3
        case .off: 1.1
        case .rest, .work, .ask: nil
        }
    }

    static func loops(_ mood: BotCreatureMood) -> Bool { mood != .off }

    static func still(_ mood: BotCreatureMood) -> BotCreaturePose { mood == .off ? .settledOff : .resting }

    static func beat(_ creature: BotCreature, _ tint: BotCreatureTint) -> Double {
        let creatureIndex = BotCreature.allCases.firstIndex(of: creature) ?? 0
        let tintIndex = BotCreatureTint.allCases.firstIndex(of: tint) ?? 0
        return Double((creatureIndex * 7 + tintIndex * 5) % 17) / 5
    }

    static func pose(at time: Double, _ mood: BotCreatureMood, _ creature: BotCreature,
                     settled: Bool = false) -> BotCreaturePose {
        var pose = BotCreaturePose()
        let t = time.truncatingRemainder(dividingBy: loop)
        switch mood {
        case .rest:
            blink(&pose, t, 1.2)
            pose.squash = 0.012 * wave(t, 1)
        case .work:
            blink(&pose, t, 2.3)
            work(&pose, creature, t)
        case .ask:
            blink(&pose, t, 1.5)
            let lean = ease(t / 0.35) * (1 - ease((t - 2.3) / 0.45))
            pose.tilt = 9 * lean
            pose.brow = 0.035 * lean
            pose.y = creature == .owl ? -0.012 * lean : 0
            pose.wing = 7 * lean
        case .done:
            blink(&pose, t, 2.2)
            hop(&pose, t, 0.1, 0.52, 0.13)
            hop(&pose, t, 0.72, 0.52, 0.07)
            if t < 1.24 { pose.wing = 14 * wave(t, 20) }
        case .off:
            pose.away = settled ? 1 : ease((t - 0.7) / 0.4) * (1 - ease((t - 3) / 0.35))
        }
        return pose
    }

    private static func wave(_ t: Double, _ turns: Double, _ shift: Double = 0) -> Double {
        sin((t / loop * turns + shift) * 2 * halfTurn)
    }

    private static func blink(_ pose: inout BotCreaturePose, _ t: Double, _ start: Double) {
        let b = t - start
        if b > 0, b < 0.2 { pose.lid = abs(b - 0.1) / 0.1 * 0.9 + 0.1 }
    }

    private static func hop(_ pose: inout BotCreaturePose, _ t: Double, _ start: Double, _ long: Double, _ high: Double) {
        let q = (t - start) / long
        if q > 0, q < 1 {
            pose.lift += high * sin(q * halfTurn)
            pose.squash += q < 0.14 || q > 0.88 ? -0.05 : 0.025
        }
    }

    private static func work(_ pose: inout BotCreaturePose, _ creature: BotCreature, _ t: Double) {
        let side = ease((t - 0.2) / 0.3) - 2 * ease((t - 1.5) / 0.35) + ease((t - 2.9) / 0.3)
        switch creature {
        case .owl:
            pose.x = 0.022 * side
            pose.tilt = 2.5 * side
            pose.brow = 0.008
        case .snail:
            pose.squash = -0.035 * wave(t, 2)
            pose.slide = 0.02 * wave(t, 2, -0.14)
        case .ladybug:
            pose.slide = 0.035 * wave(t, 1)
            pose.tilt = 1.6 * wave(t, 8)
            pose.squash = 0.012 * wave(t, 8, 0.25)
        case .bee:
            pose.wing = 15 * wave(t, 17)
            pose.lift = 0.05 + 0.02 * wave(t, 2)
            pose.tilt = 2.5 * wave(t, 1)
        case .frog:
            hop(&pose, t, 0.3, 0.45, 0.08)
            hop(&pose, t, 1.9, 0.45, 0.08)
        case .sparrow:
            for start in [0.3, 0.65, 1.9, 2.25] {
                let q = (t - start) / 0.3
                if q > 0, q < 1 { pose.tilt = 9 * sin(q * halfTurn) }
            }
        case .hedgehog:
            pose.slide = 0.03 * wave(t, 1)
            pose.tilt = 2 * wave(t, 6)
        case .mole:
            pose.squash = -0.05 * abs(wave(t, 2))
            pose.tilt = 2 * wave(t, 2)
        case .caterpillar:
            pose.squash = 0.045 * wave(t, 2)
            pose.slide = 0.02 * wave(t, 2, 0.2)
        case .butterfly:
            pose.wide = 0.86 + 0.14 * wave(t, 6, 0.25)
            pose.lift = 0.05 + 0.025 * wave(t, 2)
        case .mushroom:
            pose.tilt = 4 * wave(t, 1)
            pose.squash = 0.018 * wave(t, 2)
        case .rabbit:
            hop(&pose, t, 0.3, 0.32, 0.09)
            hop(&pose, t, 0.68, 0.32, 0.06)
            hop(&pose, t, 2.0, 0.32, 0.09)
        }
    }
}

struct BotFaceMotionGate: Equatable, Sendable {
    var animation: BotFaceAnimation
    var mood: BotCreatureMood
    var reduceMotion: Bool
    var isVisible: Bool
    var isPulsing: Bool

    var runs: Bool {
        guard !reduceMotion, isVisible else { return false }
        switch animation {
        case .still: return false
        case .pulse: return isPulsing
        case .continuous: return BotCreatureMotion.loops(mood) || isPulsing
        }
    }

    static func pulses(_ animation: BotFaceAnimation, into mood: BotCreatureMood) -> Bool {
        switch animation {
        case .still: false
        case .pulse: BotCreatureMotion.pulseLength(mood) != nil
        case .continuous: mood == .off
        }
    }
}
