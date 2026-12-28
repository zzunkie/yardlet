import WinSDK

enum WindowsShellOpening {
    static func start(_ target: String, parameters: String = "") {
        run { _ = open(target, parameters: parameters) }
    }

    static func run(_ work: @escaping @Sendable () -> Void) {
        WindowsThread.start("Yardlet opening") {
            let started = CoInitializeEx(nil, DWORD(COINIT_APARTMENTTHREADED.rawValue | COINIT_DISABLE_OLE1DDE.rawValue))
            defer { if started >= 0 { CoUninitialize() } }
            work()
        }
    }

    static func open(_ target: String, parameters: String = "") -> Bool {
        "open".withCString(encodedAs: UTF16.self) { verb in
            target.withCString(encodedAs: UTF16.self) { target in
                parameters.withCString(encodedAs: UTF16.self) { parameters in
                    var opening = SHELLEXECUTEINFOW()
                    opening.cbSize = DWORD(MemoryLayout<SHELLEXECUTEINFOW>.size)
                    opening.fMask = ULONG(SEE_MASK_NOASYNC)
                    opening.lpVerb = verb
                    opening.lpFile = target
                    opening.lpParameters = parameters
                    opening.nShow = SW_SHOWNORMAL
                    return ShellExecuteExW(&opening)
                }
            }
        }
    }
}
