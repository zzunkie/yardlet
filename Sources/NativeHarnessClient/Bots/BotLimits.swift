import Foundation

enum BotLimits {
    static let exchangesWithoutPerson = 6
    static let sendUndoSeconds: TimeInterval = 5
    static let memoryTokenBudget = 3_000
    static let cleanupReadCharacters = 40_000
    static let cleanupNewLinesPerDay = 6
    static let quietHoursBeforeCleanup: TimeInterval = 4 * 3_600
    static let failuresBeforePause = 3
    static let similarMemoriesShown = 3
    static let similarMemoryScore = 0.4
    static let forgottenMatchScore = 0.85
    static let memoryLineCharacters = 500
    static let promiseTextCharacters = 2_000
    static let promiseHorizon: TimeInterval = 366 * 86_400
}
