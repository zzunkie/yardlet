import Foundation
import WinSDK

enum Trash {
    private static let recycles: DWORD = 0x0008_0000
    private static let stopsAtFirstFailure: DWORD = 0x0010_0000

    static func move(_ url: URL) throws {
        let path = url.nativePath
        let started = CoInitializeEx(nil, DWORD(COINIT_APARTMENTTHREADED.rawValue))
        defer { if started >= 0 { CoUninitialize() } }
        guard recycle(path), !FileManager.default.fileExists(atPath: path) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
    }

    private static func recycle(_ path: String) -> Bool {
        var itemID = GUID(Data1: 0x4382_6D1E, Data2: 0xE718, Data3: 0x42EE,
                          Data4: (0xBC, 0x55, 0xA1, 0xE2, 0x61, 0xC3, 0x7B, 0xFE))
        var opened: UnsafeMutableRawPointer?
        guard path.withCString(encodedAs: UTF16.self, { SHCreateItemFromParsingName($0, nil, &itemID, &opened) }) >= 0,
              let item = opened?.assumingMemoryBound(to: IShellItem.self) else { return false }
        defer { _ = item.pointee.lpVtbl.pointee.Release(item) }

        var classID = GUID(Data1: 0x3AD0_5575, Data2: 0x8857, Data3: 0x4850,
                           Data4: (0x92, 0x77, 0x11, 0xB8, 0x5B, 0xDB, 0x8E, 0x09))
        var interfaceID = GUID(Data1: 0x947A_AB5F, Data2: 0x0A5C, Data3: 0x4C13,
                               Data4: (0xB4, 0xD6, 0x4B, 0xF7, 0x83, 0x6F, 0xC9, 0xF8))
        var created: UnsafeMutableRawPointer?
        guard CoCreateInstance(&classID, nil, DWORD(CLSCTX_INPROC_SERVER.rawValue), &interfaceID, &created) >= 0,
              let operation = created?.assumingMemoryBound(to: IFileOperation.self) else { return false }
        let calls = operation.pointee.lpVtbl.pointee
        defer { _ = calls.Release(operation) }

        let flags = DWORD(FOF_ALLOWUNDO) | DWORD(FOF_NOCONFIRMATION) | DWORD(FOF_SILENT) | DWORD(FOF_NOERRORUI)
            | DWORD(FOF_WANTNUKEWARNING) | recycles | stopsAtFirstFailure
        guard calls.SetOperationFlags(operation, flags) >= 0, calls.DeleteItem(operation, item, nil) >= 0,
              calls.PerformOperations(operation) >= 0 else { return false }
        var stopped: WindowsBool = false
        return calls.GetAnyOperationsAborted(operation, &stopped) >= 0 && !stopped.boolValue
    }
}
