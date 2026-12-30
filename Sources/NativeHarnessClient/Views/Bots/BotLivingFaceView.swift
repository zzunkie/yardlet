import SwiftUI

struct BotLivingFaceView: View {
    let source: BotFaceSource
    var size: CGFloat = 18
    var mood: BotCreatureMood = .rest
    var animation: BotFaceAnimation = .still
    var name: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var windowShows = false
    @State private var onScreen = false
    @State private var pulseStart: Date?

    private var gate: BotFaceMotionGate {
        BotFaceMotionGate(animation: animation, mood: mood, reduceMotion: reduceMotion, isVisible: windowShows && onScreen,
                          isPulsing: pulseStart != nil)
    }

    var body: some View {
        content
            .background { PersonalAgentWindowVisibility { visible, _ in windowShows = visible }.accessibilityHidden(true) }
            .onAppear { onScreen = true }
            .onDisappear { onScreen = false }
            .onChange(of: mood) { _, new in
                pulseStart = BotFaceMotionGate.pulses(animation, into: new) ? Date() : nil
            }
            .task(id: pulseStart) {
                guard let pulseStart, let length = BotCreatureMotion.pulseLength(mood) else { return }
                try? await Task.sleep(for: .seconds(max(0, length - Date().timeIntervalSince(pulseStart))))
                if !Task.isCancelled, self.pulseStart == pulseStart { self.pulseStart = nil }
            }
    }

    @ViewBuilder private var content: some View {
        if gate.runs {
            TimelineView(.animation(minimumInterval: 1 / BotCreatureMotion.framesPerSecond)) { context in
                BotFaceView(source: source, size: size, pose: pose(at: context.date), name: name)
            }
        } else {
            BotFaceView(source: source, size: size, pose: BotCreatureMotion.still(mood), name: name)
        }
    }

    private var motionLook: BotCreatureLook {
        if case let .creature(look) = source { return look }
        return .standard
    }

    private func pose(at date: Date) -> BotCreaturePose {
        let look = motionLook
        if let pulseStart {
            let elapsed = date.timeIntervalSince(pulseStart)
            return BotCreatureMotion.pose(at: min(elapsed, BotCreatureMotion.loop - 0.01), mood, look.creature,
                                          settled: mood == .off && elapsed >= (BotCreatureMotion.pulseLength(.off) ?? 0))
        }
        return BotCreatureMotion.pose(at: date.timeIntervalSinceReferenceDate + BotCreatureMotion.beat(look.creature, look.tint),
                                      mood, look.creature)
    }
}
