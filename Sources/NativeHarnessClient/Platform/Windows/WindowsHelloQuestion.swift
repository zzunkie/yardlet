import Foundation
@_spi(WinRTInternal) @preconcurrency import UWP
@_spi(WinRTInternal) @preconcurrency import WindowsFoundation
import WinSDK

enum WindowsHelloQuestion {
    static let name: StaticString = "Windows.Security.Credentials.UI.UserConsentVerifier"

    static let usesCOM = {
        var cookie: CO_MTA_USAGE_COOKIE?
        return CoIncrementMTAUsage(&cookie) >= 0
    }()

    @MainActor static var mainWindow: @MainActor () -> UInt64? = { nil }

    @MainActor
    static var asker: UInt? {
        var process: DWORD = 0
        if let front = GetForegroundWindow(), GetWindowThreadProcessId(front, &process) != 0, process == GetCurrentProcessId() {
            return UInt(bitPattern: front)
        }
        guard let window = mainWindow().flatMap({ HWND(bitPattern: UInt($0)) }), IsWindowVisible(window), !IsIconic(window) else {
            return nil
        }
        return UInt(bitPattern: window)
    }

    static func mayComeForward() {
        if WindowsForeground.isYardlet { AllowSetForegroundWindow(DWORD.max) }
    }

    static func isConfirmed(_ words: String, over window: UInt?) async -> Bool {
        guard usesCOM else { return false }
        mayComeForward()
        if let window, let question = try? ask(words, over: window) { return await question.isConfirmed() }
        let verifier: __ABI_Windows_Security_Credentials_UI.IUserConsentVerifierStatics? = try? RoGetActivationFactory(name)
        return (try? await verifier?.RequestVerificationAsync(words)?.get()) == .verified
    }

    private static func ask(_ words: String, over window: UInt) throws -> Question {
        let verifier: Verifier = try RoGetActivationFactory(name)
        return Question(operation: try verifier.ask(words, over: window))
    }

    private struct Question: @unchecked Sendable {
        let operation: UWP.IAsyncOperationUserConsentVerificationResult

        func isConfirmed() async -> Bool {
            await WindowsHelloWindow.wait(for: operation) { done in try operation.put_Completed { _, _ in done() } }
            return (try? operation.GetResults()) == .verified
        }
    }

    final class Verifier: WindowsFoundation.IInspectable {
        private typealias Ask = @convention(c) (UnsafeMutableRawPointer, HWND?, UnsafeMutableRawPointer?, UnsafeRawPointer,
                                                UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32

        override class var IID: WindowsFoundation.IID {
            WindowsFoundation.IID(Data1: 0x39E0_50C3, Data2: 0x4E74, Data3: 0x441A,
                                  Data4: (0x8D, 0xC0, 0xB8, 0x11, 0x04, 0xDF, 0x94, 0x9C))
        }

        func ask(_ words: String, over window: UInt) throws -> UWP.IAsyncOperationUserConsentVerificationResult {
            let words = try HString(words), ask = firstMethod(as: Ask.self)
            var kind = UWP.IAsyncOperationUserConsentVerificationResult.IID
            return UWP.IAsyncOperationUserConsentVerificationResult(try answer { operation in
                withExtendedLifetime(words) {
                    ask.call(ask.this, HWND(bitPattern: window), UnsafeMutableRawPointer(words.get()), &kind, &operation)
                }
            })
        }
    }
}
