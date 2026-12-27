import UWP
import WinSDK

enum WindowsComponents {
    static let stayLoaded = {
        var cookie: CO_MTA_USAGE_COOKIE?
        return CoIncrementMTAUsage(&cookie) >= 0
    }()

    static func memoryStream() -> InMemoryRandomAccessStream {
        _ = stayLoaded
        return InMemoryRandomAccessStream()
    }
}
