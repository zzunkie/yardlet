#if os(Windows)
import Foundation
import WinSDK

enum WindowsThread {
    private final class Work {
        let run: @Sendable () -> Void

        init(_ run: @escaping @Sendable () -> Void) { self.run = run }
    }

    static func start(_ name: String, _ run: @escaping @Sendable () -> Void) {
        let work = Unmanaged.passRetained(Work(run))
        let thread = CreateThread(nil, 0, { work in
            if let work { Unmanaged<Work>.fromOpaque(work).takeRetainedValue().run() }
            return 0
        }, work.toOpaque(), 0, nil)
        guard let thread else {
            work.release()
            return DispatchQueue.global().async(execute: run)
        }
        _ = name.withCString(encodedAs: UTF16.self) { SetThreadDescription(thread, $0) }
        CloseHandle(thread)
    }
}
#endif
