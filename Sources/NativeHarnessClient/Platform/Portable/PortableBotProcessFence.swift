import Foundation

enum BotProcessFences {
    static var current: any BotProcessFencing { BotFenceWithoutAdmin() }
}
