import SwiftUI

private struct PauseTranscriptFollowingKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var pauseTranscriptFollowing: @MainActor @Sendable () -> Void {
        get { self[PauseTranscriptFollowingKey.self] }
        set { self[PauseTranscriptFollowingKey.self] = newValue }
    }
}

struct TranscriptScrollFollowState: Equatable {
    var isFollowing = true
    private(set) var isNearBottom = true

    var showsLatest: Bool { !isFollowing && !isNearBottom }

    mutating func observe(distance: CGFloat, userDriven: Bool) {
        isNearBottom = max(0, distance) <= 48
        if userDriven { isFollowing = isNearBottom }
    }

    mutating func pendingRequestsChanged(from old: Set<String>, to new: Set<String>) -> Bool {
        guard !new.isSubset(of: old) else { return false }
        isFollowing = true
        return true
    }
}

struct LatestResponseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(L10n.string("Latest response"), systemImage: "arrow.down")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(ParityTheme.elevated, in: Capsule(style: .circular))
                .overlay { Capsule(style: .circular).stroke(ParityTheme.strongSeparator) }
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(L10n.string("Return to the latest response and follow new messages"))
        .padding(12)
    }
}
