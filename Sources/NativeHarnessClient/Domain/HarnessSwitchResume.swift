import Foundation

enum HarnessSwitchResume {
    static func meansSessionGone(_ error: any Error) -> Bool {
        if ClaudeSessionNotFound.explains(error) { return true }
        if (error as? CodexRPCRequestFailure)?.isUnsavedThread == true { return true }
        if case HarnessAdapterError.capabilityUnavailable = error { return true }
        let text = error.localizedDescription.lowercased()
        return ["not found", "no rollout found", "thread not loaded", "does not exist", "no such session"]
            .contains { text.contains($0) }
    }
}
