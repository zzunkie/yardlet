import Foundation

struct WebPageRest: Equatable {
    static let useTime: Duration = .seconds(60)

    var isWatched = false
    var isUsed = false
    var isPlaying = false
    var isCapturing = false
    var isLoading = false
    var isDownloading = false
    var hasQuestion = false
    var hasKeyboard = false
    var isFullScreen = false
    var hasCover = false
    var hasDevTools = false

    var reason: String? {
        if isWatched { return "watched" }
        if isUsed { return "used" }
        if isPlaying { return "sound" }
        if isCapturing { return "capturing" }
        if isLoading { return "loading" }
        if isDownloading { return "download" }
        if hasQuestion { return "question" }
        if hasKeyboard { return "keyboard" }
        if isFullScreen { return "full screen" }
        if hasCover { return "picture" }
        return hasDevTools ? "devtools" : nil
    }

    func rests(isAway: Bool, isResting: Bool) -> Bool {
        isAway && (isResting ? !isWatched && !isUsed : reason == nil)
    }

    static func isUsed(at last: ContinuousClock.Instant?, now: ContinuousClock.Instant = .now) -> Bool {
        last.map { now - $0 < useTime } ?? false
    }
}
