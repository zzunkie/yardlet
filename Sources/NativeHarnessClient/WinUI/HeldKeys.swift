import UWP
import WinSDK
import WinUI

struct HeldKeyPress {
    struct Message {
        var key: Int32
        var window: UInt
        var isHeld: Bool
        var isControlDown = false
        var sent: UInt32
        var seen: UInt32
    }

    enum Place {
        case control
        case lines
        case terminal
        case page
    }

    static let inputMethodPause: Int32 = 100

    private var window: UInt?
    private var composed: UInt32?
    private var isCarried = false

    mutating func placeTookKeyboard(whileDown isDown: Bool) { isCarried = isDown }

    mutating func ignores(_ message: Message, in place: @autoclosure () -> Place) -> Bool {
        guard message.isHeld else {
            window = message.window
            composed = message.key == VK_PROCESSKEY ? message.seen : nil
            isCarried = false
            return false
        }
        guard [VK_RETURN, VK_ESCAPE, VK_SPACE].contains(message.key) else { return false }
        guard message.window == window else { return true }
        guard message.key != VK_SPACE else { return false }
        let place = place()
        if place == .page { return false }
        if let composed { return Int32(bitPattern: message.sent &- composed) >= Self.inputMethodPause }
        if isCarried { return true }
        return switch place {
        case .control: true
        case .lines: message.key == VK_ESCAPE || message.isControlDown
        case .terminal, .page: false
        }
    }
}

@MainActor
enum HeldKeys {
    private static var press = HeldKeyPress()
    private static var field: (control: WinUI.Control, place: HeldKeyPress.Place)?

    static func repeats(in field: WinUI.Control, as place: HeldKeyPress.Place = .lines) {
        field.gotFocus.addHandler { sender, _ in
            guard let control = sender as? WinUI.Control else { return }
            Self.field = (control, place)
            press.placeTookKeyboard(whileDown: isDown(VK_RETURN) || isDown(VK_ESCAPE))
        }
        field.lostFocus.addHandler { sender, _ in
            guard let control = sender as? WinUI.Control, Self.field?.control == control else { return }
            Self.field = nil
        }
    }

    static func ignores(_ message: MSG) -> Bool {
        press.ignores(.init(key: Int32(truncatingIfNeeded: message.wParam), window: UInt(bitPattern: message.hwnd),
                            isHeld: message.lParam & 0x4000_0000 != 0, isControlDown: TaskKeys.isControlDown,
                            sent: UInt32(message.time), seen: UInt32(GetTickCount())),
                      in: place(of: message))
    }

    private static func place(of message: MSG) -> HeldKeyPress.Place {
        if WebPageKeys.isPage(message.hwnd) { return .page }
        guard let field, field.control.focusState != .unfocused else { return .control }
        return field.place
    }

    private static func isDown(_ key: Int32) -> Bool {
        GetKeyState(key) < 0
    }
}
