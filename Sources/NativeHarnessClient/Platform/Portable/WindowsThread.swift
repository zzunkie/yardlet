#if os(Windows)
import Foundation
import WinSDK

enum WindowsThread {
    private final class Work {
        let run: @Sendable () -> Void

        init(_ run: @escaping @Sendable () -> Void) { self.run = run }
    }

    static func start(_ name: String, stackSize: Int = 0, _ run: @escaping @Sendable () -> Void) {
        let work = Unmanaged.passRetained(Work(run))
        let thread = CreateThread(nil, SIZE_T(stackSize), { work in
            if let work { Unmanaged<Work>.fromOpaque(work).takeRetainedValue().run() }
            return 0
        }, work.toOpaque(), DWORD(STACK_SIZE_PARAM_IS_A_RESERVATION), nil)
        guard let thread else {
            work.release()
            return DispatchQueue.global().async(execute: run)
        }
        _ = name.withCString(encodedAs: UTF16.self) { SetThreadDescription(thread, $0) }
        CloseHandle(thread)
    }
}
#endif
