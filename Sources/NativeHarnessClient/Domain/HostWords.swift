import Foundation

enum HostWords {
#if os(Windows)
    static let kind = "PC"

    static func largeFilesLeftAsPointers(_ count: Int, in title: String) -> String {
        L10n.format("In the worktree of “%@”, %lld Git LFS files stay pointers: their content isn't on this PC.", title, count)
    }

    static var personalAgentAddress: String {
        L10n.string("This address is on the dot's computer, so it cannot be opened on this PC.")
    }

    static var hermesNotRunning: String { L10n.string("Hermes is not running on this PC. Try again to start it.") }

    static func runsProgram(_ summary: String) -> String { L10n.format("On this PC · %@", summary) }

    static var fillInForm: String { L10n.string("Fill in this form on the PC.") }

    static var secretAnswer: String { L10n.string("This question takes a secret answer. Answer it on the PC.") }

    static var reviewPlan: String { L10n.string("Review this plan on the PC.") }

    static func onlyHere(_ choices: String) -> String { L10n.format("Only on the PC: %@", choices) }

    static var keepsKeysHidden: String { L10n.string("Turn off “Hide keys and tokens” on the PC itself.") }

    static var remoteHost: String { L10n.string("Another computer") }
#else
    static let kind = "Mac"

    static func largeFilesLeftAsPointers(_ count: Int, in title: String) -> String {
        L10n.format("In the worktree of “%@”, %lld Git LFS files stay pointers: their content isn't on this Mac.", title, count)
    }

    static var personalAgentAddress: String {
        L10n.string("This address is on the dot's computer, so it cannot be opened on this Mac.")
    }

    static var hermesNotRunning: String { L10n.string("Hermes is not running on this Mac. Try again to start it.") }

    static func runsProgram(_ summary: String) -> String { L10n.format("On this Mac · %@", summary) }

    static var fillInForm: String { L10n.string("Fill in this form on the Mac.") }

    static var secretAnswer: String { L10n.string("This question takes a secret answer. Answer it on the Mac.") }

    static var reviewPlan: String { L10n.string("Review this plan on the Mac.") }

    static func onlyHere(_ choices: String) -> String { L10n.format("Only on the Mac: %@", choices) }

    static var keepsKeysHidden: String { L10n.string("Turn off “Hide keys and tokens” on the Mac itself.") }

    static var remoteHost: String { L10n.string("Remote Mac") }
#endif
}
