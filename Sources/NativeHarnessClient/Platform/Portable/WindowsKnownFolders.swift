#if os(Windows)
import Foundation
import WinSDK

enum WindowsKnownFolders {
    private static let profile = ask(GUID(Data1: 0x5E6C_858F, Data2: 0x0E22, Data3: 0x4760,
                                          Data4: (0x9A, 0xFE, 0xEA, 0x33, 0x17, 0xB6, 0x71, 0x73)))
    private static let desktop = ask(GUID(Data1: 0xB4BF_CC3A, Data2: 0xDB2C, Data3: 0x424C,
                                          Data4: (0xB0, 0x29, 0x7F, 0xE9, 0x9A, 0x87, 0xC6, 0x41)))
    private static let documents = ask(GUID(Data1: 0xFDD3_9AD0, Data2: 0x238F, Data3: 0x46AF,
                                            Data4: (0xAD, 0xB4, 0x6C, 0x85, 0x48, 0x03, 0x69, 0xC7)))
    private static let downloads = ask(GUID(Data1: 0x374D_E290, Data2: 0x123F, Data3: 0x4565,
                                            Data4: (0x91, 0x64, 0x39, 0xC4, 0x92, 0x5E, 0x46, 0x7B)))

    static func place(of folder: PersonalFolder, home: URL) -> URL? {
        guard let profile, PathRules.current.key(PathRules.current.path(of: home)) == PathRules.current.key(profile.nativePath)
        else { return nil }
        return switch folder {
        case .desktop: desktop
        case .documents: documents
        case .downloads: downloads
        }
    }

    private static func ask(_ folder: GUID) -> URL? {
        var folder = folder
        var path: PWSTR?
        defer { CoTaskMemFree(path) }
        guard SHGetKnownFolderPath(&folder, DWORD(KF_FLAG_DONT_VERIFY.rawValue), nil, &path) >= 0, let path else { return nil }
        let place = URL(filePath: String(decodingCString: path, as: UTF16.self), directoryHint: .isDirectory)
        return DiskLook.isQuick(place) && DiskLook.holdsFolder(place) ? place : nil
    }
}
#endif
