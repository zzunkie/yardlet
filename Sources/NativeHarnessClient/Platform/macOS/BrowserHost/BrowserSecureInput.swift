import AppKit
import Carbon

@MainActor
protocol BrowserSecureInputSystem: AnyObject {
    func isKeyWindow(_ window: NSWindow) -> Bool
    func setSecureEventInput(_ isEnabled: Bool)
    func setRomanInputSourcesOnly(_ isOnly: Bool, in context: NSTextInputContext?)
}

@MainActor
enum BrowserSecureInput {
    static var system: any BrowserSecureInputSystem = {
#if DEBUG
        if QABackground.isOn || NSClassFromString("XCTestCase") != nil { return BrowserSecureInputRecorder() }
#endif
        return MacSecureInputSystem()
    }()
}

@MainActor
final class MacSecureInputSystem: BrowserSecureInputSystem {
    func isKeyWindow(_ window: NSWindow) -> Bool { window.isKeyWindow }

    func setSecureEventInput(_ isEnabled: Bool) {
        _ = isEnabled ? EnableSecureEventInput() : DisableSecureEventInput()
    }

    func setRomanInputSourcesOnly(_ isOnly: Bool, in context: NSTextInputContext?) {
        context?.allowedInputSourceLocales = isOnly ? [NSAllRomanInputSourcesLocaleIdentifier] : nil
    }
}

#if DEBUG
@MainActor
final class BrowserSecureInputRecorder: BrowserSecureInputSystem {
    var windowIsKey = true
    private(set) var secureEventInputCount = 0
    private(set) var calls: [String] = []

    func isKeyWindow(_ window: NSWindow) -> Bool { windowIsKey }

    func setSecureEventInput(_ isEnabled: Bool) {
        secureEventInputCount += isEnabled ? 1 : -1
        calls.append(isEnabled ? "secure on" : "secure off")
    }

    func setRomanInputSourcesOnly(_ isOnly: Bool, in context: NSTextInputContext?) {
        calls.append(isOnly ? "roman only" : "all sources")
    }
}
#endif
