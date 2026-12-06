import Foundation
import WinSDK

enum WindowsFileExplorer {
    @discardableResult
    static func reveal(_ url: URL) -> Bool {
        let selection = "/select,\"\(url.nativePath)\""
        let result = "open".withCString(encodedAs: UTF16.self) { verb in
            "explorer.exe".withCString(encodedAs: UTF16.self) { program in
                selection.withCString(encodedAs: UTF16.self) { parameters in
                    ShellExecuteW(nil, verb, program, parameters, nil, SW_SHOWNORMAL)
                }
            }
        }
        return Int(bitPattern: result) > 32
    }
}
