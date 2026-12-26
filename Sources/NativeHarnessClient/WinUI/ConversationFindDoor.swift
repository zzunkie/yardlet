import Foundation

@MainActor
final class ConversationFindDoor {
    private(set) var isOpen = false
    var open: @MainActor () -> Void = {}
    var close: @MainActor () -> Void = {}
    var onChange: @MainActor () -> Void = {}

    func toggle() {
        if isOpen { close() } else { open() }
    }

    func show(isOpen next: Bool) {
        guard next != isOpen else { return }
        isOpen = next
        onChange()
    }
}
