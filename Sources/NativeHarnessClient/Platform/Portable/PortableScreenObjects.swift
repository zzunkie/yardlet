import Foundation

@MainActor
final class AccountLoginController {
    private(set) var isRunning = false
    var phase: AccountConnectionPhase { .cancelled }

    var connectionVerified: Bool { false }
    var onSuccessfulCompletion: (() -> Void)?
    func start(_ command: AccountInteractiveCommand, verifySuccessfulExit: (() async -> Bool)? = nil) {}
    func stop() {}
    func completeVerifiedConnection() {}
}

@MainActor
final class BrowserPreviewModel {
    private(set) var address = ""
    private(set) var title = ""
    private(set) var isLoading = false
    var onChange: (() -> Void)?

    init(preferences: BrowserPreviewPreferences = .init()) {
        address = preferences.address
    }

    func navigate() {}

    func terminateForApplicationShutdown() {}
}

@MainActor
final class ConversationRenderState {
    init() {}
}
