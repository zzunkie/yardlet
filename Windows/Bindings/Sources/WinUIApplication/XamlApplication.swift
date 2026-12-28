import CMainQueue
import CWindowsAppSDK
import Foundation
import WinAppSDK
import WinSDK
import WindowsFoundation
@_spi(WinRTInternal) import WinUI

open class XamlApplication: Application, IXamlMetadataProvider {
    public enum StartFailure: Swift.Error {
        case call(String, HRESULT)
    }

    public required override init() {
        super.init()
    }

    @MainActor public static var keyDown: (@MainActor (MSG) -> Bool)?
    @MainActor public static var turned: (@MainActor (_ busy: Bool) -> Void)?

    @MainActor private static var isRunningMainQueue = false

    @MainActor
    public static func runMainQueue() {
        guard !isRunningMainQueue else { return }
        isRunningMainQueue = true
        defer { isRunningMainQueue = false }
        _dispatch_main_queue_callback_4CF(nil)
    }

    open class func willStart() {}

    open func launched() {}

    open func shutDown(exitCode: Int32) {}

    override public func onLaunched(_ args: WinUI.LaunchActivatedEventArgs!) throws {
        resources.mergedDictionaries.append(XamlControlsResources())
        launched()
    }

    @MainActor
    public static func main() {
        Self.willStart()
        do {
            try startWindowsAppRuntime()
            let queue = try DispatcherQueueController.createOnCurrentThread()
            let application = Self()
            let xaml = try WindowsXamlManager.initializeForCurrentThread()
            application.dispatcherShutdownMode = .onLastWindowClose
            withExtendedLifetime((queue, xaml)) {
                application.shutDown(exitCode: runMessageLoop())
                try? queue?.shutdownQueue()
            }
        } catch {
            fatalError("The application did not start: \(error)")
        }
    }

    private lazy var controlsMetadata = XamlControlsXamlMetaDataProvider()

    override open func queryInterface(_ iid: WindowsFoundation.IID) -> IUnknownRef? {
        if iid == __ABI_Microsoft_UI_Xaml_Markup.IXamlMetadataProviderWrapper.IID {
            return __ABI_Microsoft_UI_Xaml_Markup.IXamlMetadataProviderWrapper(self)?.queryInterface(iid)
        }
        return super.queryInterface(iid)
    }

    public func getXamlType(_ type: TypeName) throws -> AnyIXamlType! {
        try controlsMetadata.getXamlType(type)
    }

    public func getXamlType(_ fullName: String) throws -> AnyIXamlType! {
        try controlsMetadata.getXamlType(fullName)
    }

    public func getXmlnsDefinitions() throws -> [XmlnsDefinition] {
        try controlsMetadata.getXmlnsDefinitions()
    }

    private static func startWindowsAppRuntime() throws {
        let initialized = RoInitialize(RO_INIT_SINGLETHREADED)
        guard initialized >= 0 else { throw StartFailure.call("RoInitialize", initialized) }
        try bootstrap(MddBootstrapInitializeOptions_OnNoMatch_ShowUI)
    }

    public static func startWindowsAppRuntimeWithoutWindow() throws {
        try bootstrap(MddBootstrapInitializeOptions_None)
    }

    private static func bootstrap(_ options: MddBootstrapInitializeOptions) throws {
        var minimum = PACKAGE_VERSION()
        minimum.Version = UInt64(WINDOWSAPPSDK_RUNTIME_VERSION_UINT64)
        let result = "".withCString(encodedAs: UTF16.self) { tag in
            MddBootstrapInitialize2(UInt32(WINDOWSAPPSDK_RELEASE_MAJORMINOR), tag, minimum, options)
        }
        guard result >= 0 else { throw StartFailure.call("MddBootstrapInitialize2", result) }
    }

    private typealias PreTranslate = @convention(c) (UnsafePointer<MSG>?) -> Bool
    private static let preTranslate: PreTranslate? = {
        guard let windowing = LoadLibraryW(Array("Microsoft.UI.Windowing.Core.dll".utf16) + [0]),
              let address = GetProcAddress(windowing, "ContentPreTranslateMessage") else { return nil }
        return unsafeBitCast(address, to: PreTranslate.self)
    }()

    private static let presses: Set<Int32> = [
        WM_KEYDOWN, WM_SYSKEYDOWN, WM_POINTERDOWN, WM_NCPOINTERDOWN,
        WM_LBUTTONDOWN, WM_RBUTTONDOWN, WM_MBUTTONDOWN, WM_XBUTTONDOWN,
        WM_NCLBUTTONDOWN, WM_NCRBUTTONDOWN, WM_NCMBUTTONDOWN, WM_NCXBUTTONDOWN,
    ]

    @MainActor
    private static func takesKey(_ message: MSG) -> Bool {
        guard let keyDown, presses.contains(Int32(truncatingIfNeeded: message.message)) else { return false }
        return keyDown(message)
    }

    private static let longestMessageRun: ULONGLONG = 50

    @MainActor
    private static func runMessageLoop() -> Int32 {
        var mainQueue: HANDLE? = _dispatch_get_main_queue_handle_4CF()
        var message = MSG()
        while true {
            var mainQueueRan = GetTickCount64()
            while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
                if message.message == UINT(WM_QUIT) { return Int32(message.wParam) }
                if !takesKey(message), !(preTranslate?(&message) ?? false) {
                    TranslateMessage(&message)
                    DispatchMessageW(&message)
                }
                guard let mainQueue, GetTickCount64() - mainQueueRan >= longestMessageRun else { continue }
                if WaitForSingleObject(mainQueue, 0) == 0 { runMainQueue() }
                mainQueueRan = GetTickCount64()
            }
            let next = RunLoop.main.limitDate(forMode: .default)
            let timeout = next.map { DWORD(max(0, min($0.timeIntervalSinceNow * 1000, 3_600_000))) } ?? DWORD(INFINITE)
            turned?(false)
            let woken = MsgWaitForMultipleObjectsEx(mainQueue == nil ? 0 : 1, &mainQueue, timeout, DWORD(QS_ALLINPUT),
                                                    DWORD(MWMO_INPUTAVAILABLE))
            turned?(true)
            if mainQueue != nil, woken == 0 {
                runMainQueue()
            }
        }
    }
}
